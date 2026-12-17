"""Dump E3 Pro registers, compare snapshots, and export confirmed mappings."""

import argparse
import asyncio
import json
from pathlib import Path
import re
import sys

from extract_segway_creds import HERE, PRIVATE, atomic_write
from verify_auth_and_capture import (
    READS, ResponseTimeout, add_connection_options, open_session, read_register,
)


MAP = HERE.parent / "E3Cockpit" / "Resources" / "e3pro_registers.json"
EVIDENCE = PRIVATE / "register-evidence"
LABELS = (
    "start_speed", "rgb_underglow", "energy_recovery", "ride_mode", "headlight", "tcs",
    "speed", "voltage", "current", "soc", "temps", "odometer", "charge_cycles", "cell_group_voltages",
)
ADDRESS = re.compile(r"0x[0-9a-f]{4}", re.IGNORECASE | re.ASCII)
HEX_BYTES = re.compile(r"(?:[0-9a-f]{2}){1,255}", re.IGNORECASE | re.ASCII)
MIN_GAP_SECONDS = 0.35
NO_REPLY_TIMEOUT = 2.0
MAX_EXTRA_PROBES = 32

# Documented E3 Series reads, hardware 261. 0x20 is ESC/MCU, 0x07 is main BMS.
# Longer documented reads cover one named data block, rather than an address sweep.
DOCUMENTED_READS = {
    0x2000 | register: size for register, size in (
        (0x3E, 2), (0x62, 2), (0x63, 2), (0x64, 2), (0x6A, 2), (0x6B, 2),
        (0x6C, 2), (0x6D, 2), (0x6E, 2), (0x6F, 2), (0x75, 2), (0x76, 2),
        (0x7A, 2), (0x7D, 2), (0x7F, 2), (0x8A, 2), (0x8B, 2), (0x8C, 2),
        (0x8D, 2), (0xB2, 2), (0xB4, 2), (0xB7, 4), (0xF3, 2),
    )
} | {
    0x0700 | register: size for register, size in (
        (0x59, 2), (0x5A, 2), (0x5B, 2), (0x8A, 2), (0x96, 16), (0xA0, 26), (0xF9, 4),
    )
} | {(board << 8) | register: size for _, _, board, register, size in READS}

# Additional discovery is confined to configuration/telemetry neighborhoods.
EXPLORATION_RANGES = {0x20: ((0x60, 0x8F), (0xF0, 0xF7)), 0x07: ((0x89, 0xA0),)}


def address_text(address):
    return f"0x{address:04X}"


def address_number(value):
    if not isinstance(value, str) or not ADDRESS.fullmatch(value):
        raise ValueError("Register addresses must use 0xBBRR with board and register bytes.")
    return int(value, 16)


def read_plan(ranges):
    plan = DOCUMENTED_READS.copy()
    for entry in ranges:
        match = re.fullmatch(r"0x([0-9a-f]{2}):0x([0-9a-f]{2})-0x([0-9a-f]{2})", entry, re.I)
        if not match:
            raise ValueError("Use --range 0x20:0x82-0x87 to select a board and inclusive range.")
        board, first, last = (int(field, 16) for field in match.groups())
        if not any(lo <= first <= last <= hi for lo, hi in EXPLORATION_RANGES.get(board, ())):
            raise ValueError("Probe range is outside the E3 ESC or BMS discovery windows.")
        for register in range(first, last + 1):
            plan.setdefault((board << 8) | register, 2)
    if len(plan) - len(DOCUMENTED_READS) > MAX_EXTRA_PROBES:
        raise ValueError(f"Use at most {MAX_EXTRA_PROBES} additional register probes per dump.")
    return tuple((address >> 8, address & 0xFF, size) for address, size in sorted(plan.items()))


def save_json(path, value):
    atomic_write(path, (json.dumps(value, indent=2) + "\n").encode("utf-8"))


async def dump(args):
    plan = read_plan(args.range)
    snapshot, missed = {}, []
    async with open_session(args, plan) as (connection, crypto, _, gen, protocol, _):
        for board, register, size in plan:
            await asyncio.sleep(MIN_GAP_SECONDS)
            address = address_text((board << 8) | register)
            try:
                _, _, _, reply = await read_register(connection, crypto, gen, protocol, board, register,
                                                  size, timeout=NO_REPLY_TIMEOUT)
            except ResponseTimeout:
                missed.append(address)
                continue
            snapshot[address] = protocol.parse_frame(reply).data.hex().upper()
    if not snapshot:
        raise RuntimeError("No register returned a valid reply. Snapshot was not written.")
    save_json(args.out, snapshot)
    if missed:
        print(f"No matching reply for {', '.join(missed)}", file=sys.stderr)
    print(f"Saved {len(snapshot)} replies to {args.out}")


def value_bytes(value):
    if not isinstance(value, str) or not HEX_BYTES.fullmatch(value):
        raise ValueError("Snapshot values must contain one or more complete hexadecimal bytes.")
    return bytes.fromhex(value)


def load_snapshot(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Expected an address-to-hex object in {path}.")
    snapshot = {}
    for key, value in data.items():
        address = address_number(key)
        if address in snapshot:
            raise ValueError(f"Duplicate register {address_text(address)} in {path}.")
        snapshot[address] = value_bytes(value)
    return snapshot


def describe(raw):
    words = [int.from_bytes(raw[i:i + 2], "little") for i in range(0, len(raw) - 1, 2)]
    return f"{raw.hex().upper()} uint8={list(raw)} uint16-LE={words or 'n/a'}"


def diff(args):
    before, after = load_snapshot(args.before), load_snapshot(args.after)
    changed = {addr: (before[addr], after[addr]) for addr in sorted(before.keys() & after.keys())
               if before[addr] != after[addr]}

    if args.verify:
        if not args.observed or not args.observed.strip():
            raise ValueError("--verify requires --observed with the independently observed change.")
        selected = sorted({address_number(address) for address in args.verify})
        for addr in selected:
            if addr not in changed or len(changed[addr][0]) != len(changed[addr][1]):
                raise ValueError(f"{address_text(addr)} needs differing, equal-width replies in both snapshots.")
        EVIDENCE.mkdir(parents=True, exist_ok=True)
        for addr in selected:
            old, new = changed[addr]
            save_json(EVIDENCE / f"{args.label}-{address_text(addr)}.json", {
                "metric": args.label, "address": address_text(addr), "observed": args.observed.strip(),
                "before_hex": old.hex().upper(), "after_hex": new.hex().upper(),
            })

    for address, (old, new) in changed.items():
        print(f"{address_text(address)}  {describe(old)} -> {describe(new)}")


def export_map(_args):
    evidence_files = sorted(EVIDENCE.glob("*.json"))
    if not evidence_files:
        raise ValueError("No confirmed diffs. Use diff --verify ADDRESS --observed DESCRIPTION first.")
    document = json.loads(MAP.read_text(encoding="utf-8"))
    if not isinstance(document, dict) or not isinstance(document.get("registers"), list):
        raise ValueError("The existing register map must contain a registers array.")
    rows = document["registers"]
    known = {(row.get("metric"), row.get("board"), row.get("register")): row for row in rows}
    if len(known) != len(rows):
        raise ValueError("The existing register map has duplicate metric/board/register entries.")

    for path in evidence_files:
        evidence = json.loads(path.read_text(encoding="utf-8"))
        metric, observed = evidence["metric"], evidence["observed"]
        address = address_number(evidence["address"])
        board, register = divmod(address, 256)
        old, new = (value_bytes(evidence[field]) for field in ("before_hex", "after_hex"))
        if (metric not in LABELS or not isinstance(observed, str) or not observed.strip()
                or old == new or len(old) != len(new)):
            raise ValueError(f"Invalid confirmed diff in {path.name}.")
        key = (metric, board, register)
        row = known.get(key, {})
        if row.get("length", len(new)) != len(new):
            raise ValueError(f"Existing length disagrees with {metric} evidence for {address_text(address)}.")
        known[key] = {**row, "metric": metric, "address": address_text(address), "board": board,
                      "register": register, "length": len(new), "access": "read", "provenance": "measured",
                      "verification": {"method": "owner-confirmed-single-variable-diff", "observed": observed,
                                       "before_hex": old.hex().upper(), "after_hex": new.hex().upper()}}

    missing = [label for label in LABELS if not any(
        row.get("metric") == label and row.get("provenance") == "measured" for row in known.values()
    )]
    document.update(registers=list(known.values()),
                    status="partially-verified" if missing else "verified", pending_metrics=missing)
    save_json(MAP, document)
    print(f"Saved {len(known)} mappings to {MAP.relative_to(HERE.parent)}")
    if missing:
        print(f"Awaiting confirmed diffs for {', '.join(missing)}")


def run_dump(args):
    try:
        from bleak.exc import BleakError
    except ImportError as error:
        raise RuntimeError("Install the BLE dependencies using phase0_python/README.md.") from error
    try:
        asyncio.run(dump(args))
    except BleakError as error:
        raise RuntimeError(str(error)) from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    scan = commands.add_parser("dump", help="Read E3 ESC and BMS registers via existing pairing")
    add_connection_options(scan)
    scan.add_argument("--out", required=True, type=Path)
    scan.add_argument("--range", action="append", default=[], metavar="0xBB:0xRR-0xRR",
                      help="Add a bounded read-only probe range")
    scan.set_defaults(action=run_dump)

    compare = commands.add_parser("diff", help="Print changes for registers present in both snapshots")
    compare.add_argument("before", type=Path)
    compare.add_argument("after", type=Path)
    compare.add_argument("--label", choices=LABELS, required=True)
    compare.add_argument("--verify", action="append", metavar="0xBBRR",
                         help="Record a changed address you independently verified. Repeat as needed.")
    compare.add_argument("--observed", help="Describe the independently observed change for --verify")
    compare.set_defaults(action=diff)

    export = commands.add_parser("export-map", help="Merge confirmed register diffs into the app resource")
    export.set_defaults(action=export_map)
    args = parser.parse_args()
    try:
        args.action(args)
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError) as error:
        parser.exit(1, f"{args.command} failed. {error}\n")
    except KeyboardInterrupt:
        parser.exit(130, "Canceled.\n")


if __name__ == "__main__":
    main()
