"""Reconnect to an already-paired E3 Pro and capture read-only BLE vectors."""

import argparse
import asyncio
from contextlib import asynccontextmanager
import json
from pathlib import Path
import re
import sys

from extract_segway_creds import CREDS, HERE, SERIAL, atomic_write


UPSTREAM = HERE / ".upstream"
FIXTURE = HERE.parent / "E3CockpitTests" / "Fixtures" / "phase0_test_vectors.json"
DEVICE_NAME = "00002a00-0000-1000-8000-00805f9b34fb"
CHARACTERISTICS = (
    ("6e400002-0000-0000-006e-696e65626f74", "6e400004-0000-0000-006e-696e65626f74"),
    ("6e400002-b5a3-f393-e0a9-e50e24dcca9e", "6e400003-b5a3-f393-e0a9-e50e24dcca9e"),
)
# Hardware 261, from the local Encryption2 spec's E3 Series table.
READS = (
    ("soc", "rBmsSOC", 0x07, 0x8F, 2),
    ("voltage", "rBMSVolt", 0x07, 0x8C, 2),
    ("current", "rBMSCur", 0x07, 0x8D, 2),
    ("speed", "rSpeed", 0x20, 0xB5, 2),
)


class ResponseTimeout(RuntimeError):
    """The request was sent but no matching reply arrived."""


class Connection:
    def __init__(self, client, write_char, notify_char, sync, allowed_reads=None):
        self.client = client
        self.write_char = write_char
        self.notify_char = notify_char
        self.sync = sync
        self.responses = asyncio.Queue()
        self.buffer = bytearray()
        self.last_rx_counter = 0
        self.authenticated = False
        self.allowed_reads = frozenset(allowed_reads if allowed_reads is not None else (
            (board, register, size) for _, _, board, register, size in READS
        ))

    def receive_notification(self, _characteristic, data):
        self.buffer.extend(data)
        while len(self.buffer) >= 3:
            start = self.buffer.find(self.sync)
            if start < 0:
                self.buffer[:] = self.buffer[-1:] if self.buffer[-1] == self.sync[0] else b""
                return
            del self.buffer[:start]
            if len(self.buffer) < 3:
                return
            size = self.buffer[2] + 13
            if len(self.buffer) < size:
                return
            self.responses.put_nowait(bytes(self.buffer[:size]))
            del self.buffer[:size]

    async def exchange(self, crypto, request, label, matches, timeout=10):
        # The only write boundary. Reject every non-allowlisted command before encryption.
        if len(request) < 7:
            raise RuntimeError("Blocked a malformed Phase 0 command.")
        index, payload = request[6], request[7:]
        board, command = request[4:6]
        handshake_allowed = board in (0x21, 0x04) and index == 0 and (
            (command == 0x5B and not payload and crypto.counter == 0) or
            (command == 0x5D and len(payload) == 14 and crypto.counter == 1)
        )
        read_allowed = (self.authenticated and command == 0x01 and len(payload) == 1 and
                        (board, index, payload[0]) in self.allowed_reads)
        if (request[:2] != self.sync or request[2] != len(payload) or request[3] != 0x3E or
                not (handshake_allowed or read_allowed)):
            raise RuntimeError("Blocked a command outside the Phase 0 allowlist.")

        if read_allowed:
            crypto.counter = max(crypto.counter, self.last_rx_counter)
        outbound = crypto.encrypt(request)
        tx_counter = crypto.counter
        with_response = "write-without-response" not in self.write_char.properties
        chunk_size = (self.client.mtu_size - 3 if with_response
                      else self.write_char.max_write_without_response_size)
        async with asyncio.timeout(10):
            for offset in range(0, len(outbound), chunk_size):
                if offset:
                    await asyncio.sleep(0.01)
                await self.client.write_gatt_char(
                    self.write_char, outbound[offset:offset + chunk_size], response=with_response)
        try:
            async with asyncio.timeout(timeout):
                while True:
                    encrypted = await self.responses.get()
                    rx_counter = int.from_bytes(encrypted[-2:], "big")
                    if (tx_counter == 0 and rx_counter != 0) or (
                        tx_counter > 0 and rx_counter <= self.last_rx_counter
                    ):
                        continue
                    plaintext, result = crypto.decrypt(encrypted)
                    if (result == 0 and self.authenticated and
                            plaintext[2:7] == bytes.fromhex("04213e2100")):
                        self.last_rx_counter = rx_counter
                        continue
                    if result == 0 and matches(plaintext):
                        self.last_rx_counter = rx_counter
                        return outbound, encrypted, plaintext
        except TimeoutError as error:
            raise ResponseTimeout(f"{label} timed out waiting for a valid scooter reply.") from error


def load_credentials(path):
    credentials = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(credentials, dict):
        raise ValueError("Run extract_segway_creds.py to create a valid credential file.")
    sn = credentials.get("sn", "")
    pwd = credentials.get("pwd", "")
    ident = credentials.get("ident", "")
    if (not isinstance(sn, str) or not SERIAL.fullmatch(sn) or
            any(not isinstance(value, str) or not re.fullmatch(r"[0-9a-fA-F]{32}", value)
                for value in (pwd, ident))):
        raise ValueError("Credential file requires a serial and 16-byte pwd and ident fields.")
    # AUTH uses the serial and password. The command ident stays local.
    return sn, bytes.fromhex(pwd)


def matches_response(frame, board, command):
    return (len(frame) >= 7 and len(frame) == frame[2] + 7 and
            frame[3:6] == bytes([board, 0x3E, command]))


async def authenticate(connection, key_name, serial, password, gen, ble_board, protocol, crypto_module):
    firmware = crypto_module.FW_DATA if gen == protocol.ProtocolGen.GEN2 else None
    crypto = crypto_module.NbCrypto(ecb_input=firmware[:16] if firmware else bytes(16))
    crypto.set_key(key_name, firmware)

    pre_comm = protocol.build_frame(ble_board, protocol.CMD_PRE_COMM, 0, gen=gen)
    _, _, response = await connection.exchange(
        crypto, pre_comm, "PRE_COMM",
        lambda frame: matches_response(frame, ble_board, protocol.CMD_PRE_COMM) and len(frame) >= 37,
    )
    pre_comm_reply = protocol.parse_frame(response)
    challenge = pre_comm_reply.data[:16]
    remote_serial = pre_comm_reply.data[16:30]
    if remote_serial.upper() != serial.encode("ascii").upper():
        raise RuntimeError("PRE_COMM reported a different scooter serial. Stopped before AUTH.")
    if pre_comm_reply.index == 0:
        raise RuntimeError("The scooter reports no stored password. Stopped before AUTH.")

    crypto.set_auth_param(challenge)
    crypto.start_sn()
    crypto.set_key(password, challenge)
    auth = protocol.build_frame(ble_board, protocol.CMD_AUTH, 0, remote_serial, gen=gen)
    _, _, response = await connection.exchange(
        crypto, auth, "AUTH", lambda frame: matches_response(frame, ble_board, protocol.CMD_AUTH),
    )
    if protocol.parse_frame(response).index != 1:
        raise RuntimeError("The scooter rejected AUTH. Check that the backup has its current pairing.")
    connection.authenticated = True
    print("Stored-password AUTH accepted.")
    return crypto, challenge


async def read_register(connection, crypto, gen, protocol, board, register, size, timeout=10):
    request = protocol.build_read(board, register, size, gen=gen)
    tx, encrypted_rx, rx = await connection.exchange(
        crypto, request, f"READ 0x{board:02X}{register:02X}",
        lambda frame: (matches_response(frame, board, protocol.CMD_READ_RESP) and
                       frame[6] == register and frame[2] == size), timeout=timeout,
    )
    return request, tx, encrypted_rx, rx


async def capture(connection, crypto, challenge, gen, protocol, crypto_module):

    vectors = []
    for metric, register_name, board, register, size in READS:
        request, tx, encrypted_rx, rx = await read_register(connection, crypto, gen, protocol, board, register, size)
        counter = crypto.counter
        rx_counter = connection.last_rx_counter
        tx_nonce = crypto_module._build_nonce(counter, challenge)
        rx_nonce = crypto_module._build_nonce(rx_counter, challenge)
        key = crypto._aes_key()
        vectors.append({
            "metric": metric, "register_name": register_name, "board": board, "register": register,
            "provenance": "measured", "challenge_hex": challenge.hex(),
            "tx_counter": counter, "rx_counter": rx_counter,
            "tx_nonce_hex": tx_nonce.hex(), "rx_nonce_hex": rx_nonce.hex(),
            "tx_mac_hex": crypto_module._cbc_mac(key, request, tx_nonce).hex(),
            "rx_mac_hex": crypto_module._cbc_mac(key, rx, rx_nonce).hex(),
            "plaintext_payload_hex": request[3:].hex(), "plaintext_tx_hex": request.hex(),
            "encrypted_tx_hex": tx.hex(), "encrypted_rx_hex": encrypted_rx.hex(), "decrypted_rx_hex": rx.hex(),
        })
        print(f"Captured {metric} ({size} response bytes).")
    return vectors


@asynccontextmanager
async def open_session(args, allowed_reads=None):
    from bleak import BleakClient, BleakScanner
    from bleak.exc import BleakError

    if not all((UPSTREAM / name).is_file() for name in ("nb_crypto.py", "nb_protocol.py")):
        raise RuntimeError("Install the pinned upstream checkout using phase0_python/README.md.")
    if str(UPSTREAM) not in sys.path:
        sys.path.insert(0, str(UPSTREAM))
    import nb_crypto
    import nb_protocol

    serial, password = load_credentials(args.creds)
    gen = nb_protocol.ProtocolGen(args.gen)
    sync = nb_protocol.build_pre_comm(gen=gen)[:2]
    advertisements = await BleakScanner.discover(return_adv=True)
    names = {serial.upper()} if not args.name else {args.name.upper()}
    devices = [device for device, adv in advertisements.values() if (
        device.address.upper() == args.address.upper() if args.address else
        any((name or "").upper() in names for name in (adv.local_name, device.name))
    )]
    if len(devices) != 1:
        raise RuntimeError("Scooter selection was ambiguous or absent. Run --scan and pass --address.")

    async with BleakClient(devices[0], timeout=15, pair=False) as client:
        pairs = CHARACTERISTICS if gen == nb_protocol.ProtocolGen.GEN3 else CHARACTERISTICS[::-1]
        for write_uuid, notify_uuid in pairs:
            write_char = client.services.get_characteristic(write_uuid)
            notify_char = client.services.get_characteristic(notify_uuid)
            if (write_char and notify_char and
                {"write", "write-without-response"}.intersection(write_char.properties)):
                break
        else:
            raise RuntimeError("The connected device has no supported Ninebot UART service.")

        key_name = (args.name or serial).encode("utf-8")
        if not args.name and client.services.get_characteristic(DEVICE_NAME):
            try:
                key_name = bytes(await client.read_gatt_char(DEVICE_NAME)).rstrip(b"\x00") or key_name
            except BleakError:
                pass  # The backup serial is the documented fallback.

        connection = Connection(client, write_char, notify_char, sync, allowed_reads)
        await client.start_notify(notify_char, connection.receive_notification)
        crypto, challenge = await authenticate(connection, key_name, serial, password, gen,
                                                args.ble_board, nb_protocol, nb_crypto)
        yield connection, crypto, challenge, gen, nb_protocol, nb_crypto


async def run(args):
    if args.scan:
        from bleak import BleakScanner

        for device, advertisement in (await BleakScanner.discover(return_adv=True)).values():
            print(f"{device.address}  {advertisement.local_name or device.name or '(unnamed)'}")
        return
    async with open_session(args) as session:
        vectors = await capture(*session)

    document = {"schema_version": 2, "status": "hardware-captured", "model": "Segway E3 Pro",
                "frame_generation": args.gen, "vectors": vectors}
    atomic_write(FIXTURE, (json.dumps(document, indent=2) + "\n").encode())
    print(f"Saved {FIXTURE.relative_to(HERE.parent)}")


def add_connection_options(parser):
    parser.add_argument("--creds", type=Path, default=CREDS, help="Local extracted credential JSON")
    parser.add_argument("--address", help="Scooter BLE address from --scan")
    parser.add_argument("--name", help="Override the exact device name for PRE_COMM key derivation")
    parser.add_argument("--gen", choices=("gen2", "gen3"), default="gen2",
                        help="Encryption2 frame variant (default: gen2 / 5AA5)")
    parser.add_argument("--ble-board", type=lambda value: int(value, 0), choices=(0x21, 0x04),
                        default=0x21, help="Handshake target (default: E3 board 0x21)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    add_connection_options(parser)
    parser.add_argument("--scan", action="store_true", help="List nearby BLE devices without connecting")
    args = parser.parse_args()
    try:
        from bleak.exc import BleakError
    except ImportError:
        parser.exit(1, "Install Bleak using phase0_python/README.md.\n")
    try:
        asyncio.run(run(args))
    except json.JSONDecodeError:
        parser.exit(1, "Capture failed. Credential JSON is invalid.\n")
    except (BleakError, ImportError, OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"Capture failed. {error}\n")
    except KeyboardInterrupt:
        parser.exit(130, "Capture canceled.\n")


if __name__ == "__main__":
    main()
