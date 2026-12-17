"""Export existing Segway Mobility pairing credentials from a local iPhone backup."""

import argparse
import base64
import binascii
from collections import defaultdict
from contextlib import closing
from io import BytesIO
import json
from pathlib import Path
import plistlib
import re
import shutil
import sqlite3
import tempfile
from urllib.parse import urlencode


HERE = Path(__file__).resolve().parent
PRIVATE = HERE / ".phase0-private"
CREDS = PRIVATE / "segway_creds.json"
QR = PRIVATE / "segway_creds.png"
BUNDLE = "com.ninebot.segway"
SERIAL = re.compile(r"[A-Z0-9]{14}", re.ASCII | re.IGNORECASE)
FIELDS = {"pwd": "pwd", "decrypt": "pwd", "ident": "ident",
          "identifier": "ident", "indentifier": "ident"}
SERIAL_FIELDS = ("sn", "serial", "serialnumber", "serial_number", "wnumber")
SQLITE_HEADER = b"SQLite format 3\x00"


def secret_bytes(value):
    if isinstance(value, bytes):
        if len(value) == 16:
            return value
        value = value.decode("ascii", errors="replace")
    if not isinstance(value, str):
        return None
    value = value.strip()
    if re.fullmatch(r"[0-9a-fA-F]{32}", value):
        return bytes.fromhex(value)
    try:
        decoded = base64.b64decode(value, validate=True)
    except (ValueError, binascii.Error):
        return None
    return decoded if len(decoded) == 16 else None


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".phase0-",
                                     suffix=".tmp", delete=False) as output:
        temporary = Path(output.name)
    try:
        temporary.write_bytes(data)
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def backup_file(root, file_id):
    if not re.fullmatch(r"[0-9a-fA-F]{40}", file_id):
        return None
    for path in (root / file_id[:2] / file_id, root / file_id):
        if path.is_file():
            return path
    return None


def read_only(path):
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)
    db.execute("PRAGMA trusted_schema=OFF")
    return db


def backup_entries(root, domains):
    manifest = root / "Manifest.db"
    if not manifest.is_file() or not (root / "Manifest.plist").is_file():
        raise ValueError("Select the device backup folder containing Manifest.db and Manifest.plist.")
    metadata = plistlib.loads((root / "Manifest.plist").read_bytes())
    if not isinstance(metadata, dict) or metadata.get("IsEncrypted") is not False:
        raise ValueError("Select a completed, unencrypted Apple Devices or iTunes backup.")
    with closing(read_only(manifest)) as db:
        for domain in domains:
            for relative_path, file_id in db.execute(
                "SELECT relativePath, fileID FROM Files WHERE domain = ? AND flags = 1",
                (domain,),
            ):
                path = backup_file(root, file_id)
                if path:
                    yield (domain, relative_path), path


def unpack_embedded(value):
    if isinstance(value, (str, bytes)):
        stripped = value.lstrip()
        try:
            if isinstance(stripped, bytes) and stripped.startswith((b"bplist00", b"<?xml", b"<plist")):
                return plistlib.loads(stripped)
            if stripped[:1] in ("{", "[", b"{", b"["):
                return json.loads(stripped)
        except (ValueError, TypeError, OverflowError, RecursionError, plistlib.InvalidFileException):
            pass
    return value


def collect(node, found, inherited_serial=None):
    node = unpack_embedded(node)
    if isinstance(node, (list, tuple)):
        for item in node:
            collect(item, found, inherited_serial)
    if not isinstance(node, dict):
        return
    values = {key.lower(): value for key, value in node.items() if isinstance(key, str)}
    # Recognize common SQLite key/value layouts, including Core Data column names.
    for key_column, value_column in (("key", "value"), ("name", "value"), ("zkey", "zvalue")):
        key = values.get(key_column)
        if isinstance(key, str) and value_column in values:
            values[key.lower()] = values[value_column]
    serial = next((values[k].upper() for k in SERIAL_FIELDS
                   if isinstance(values.get(k), str) and SERIAL.fullmatch(values[k])), inherited_serial)
    for key, value in values.items():
        prefix, _, suffix = key.rpartition("_")
        scoped_serial = prefix.upper() if SERIAL.fullmatch(prefix) else serial
        field = FIELDS.get(suffix) if scoped_serial and SERIAL.fullmatch(prefix) else FIELDS.get(key)
        if scoped_serial and field:
            decoded = secret_bytes(value)
            if decoded is not None:
                found[scoped_serial][field].add(decoded.hex())
        nested_serial = key.upper() if SERIAL.fullmatch(key) else serial
        collect(value, found, nested_serial)


def sqlite_records(path, wal):
    # iOS stores the DB and its WAL under different backup file IDs.
    with tempfile.TemporaryDirectory(prefix="e3-backup-sqlite-") as directory:
        copy = Path(directory) / "preferences.sqlite"
        shutil.copyfile(path, copy)
        if wal:
            shutil.copyfile(wal, copy.with_name(copy.name + "-wal"))
        with closing(read_only(copy)) as db:
            db.row_factory = sqlite3.Row
            for (table,) in db.execute("SELECT name FROM pragma_table_list "
                                       "WHERE schema = 'main' AND type = 'table' "
                                       "AND name NOT LIKE 'sqlite_%'"):
                identifier = table.replace('"', '""')
                for row in db.execute(f'SELECT * FROM "{identifier}"'):
                    yield dict(row)


def extract(root, domains, serial):
    entries = dict(backup_entries(root, domains))
    if not entries:
        raise ValueError("No files from the Segway Mobility app container were found in this backup.")
    found = defaultdict(lambda: {"pwd": set(), "ident": set()})
    unreadable = 0
    for (domain, relative), path in entries.items():
        try:
            with path.open("rb") as source:
                signature = source.read(16)
            if signature == SQLITE_HEADER:
                for record in sqlite_records(path, entries.get((domain, relative + "-wal"))):
                    collect(record, found)
            elif relative.lower().endswith(".plist"):
                collect(plistlib.loads(path.read_bytes()), found)
        except (OSError, ValueError, sqlite3.Error, RecursionError, plistlib.InvalidFileException):
            unreadable += 1
    matches = {sn: values for sn, values in found.items() if (serial is None or sn == serial)
               and all(values.values())}
    if not matches:
        hint = f" {unreadable} candidate file(s) could not be read." if unreadable else ""
        raise ValueError("No matching serial had both 16-byte credentials in the app backup." + hint)
    if len(matches) > 1:
        raise ValueError("Multiple vehicles found. Pass --serial with the serial from Segway Mobility.")
    sn, values = next(iter(matches.items()))
    if any(len(candidates) != 1 for candidates in values.values()):
        raise ValueError("The backup contains conflicting credentials for this vehicle.")
    return {"sn": sn, **{key: next(iter(candidates)) for key, candidates in values.items()}}


def save(credentials):
    import qrcode

    PRIVATE.mkdir(exist_ok=True)
    uri = "segway://credentials?" + urlencode(credentials)
    image = qrcode.make(uri, error_correction=qrcode.constants.ERROR_CORRECT_M,
                        box_size=10, border=4)
    png = BytesIO()
    image.save(png, format="PNG")
    atomic_write(QR, png.getvalue())
    atomic_write(CREDS, (json.dumps(credentials, indent=2) + "\n").encode())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("backup", type=Path, help="Device backup directory containing Manifest.db")
    parser.add_argument("--serial", help="Scooter serial from Segway Mobility")
    parser.add_argument("--domain", action="append", help="Extra exact Manifest.db app-group domain")
    args = parser.parse_args()
    if args.serial and not SERIAL.fullmatch(args.serial):
        parser.error("--serial must be a 14-character alphanumeric scooter serial")
    domains = {f"AppDomain-{BUNDLE}", f"AppDomainGroup-group.{BUNDLE}", *(args.domain or [])}
    try:
        credentials = extract(args.backup.resolve(), domains, args.serial and args.serial.upper())
        save(credentials)
    except (ImportError, OSError, ValueError, sqlite3.Error, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Extraction failed. {error}\n")
    sn = credentials["sn"]
    print(f"Extracted {sn[:3]}{'*' * (len(sn) - 6)}{sn[-3:]} (pwd and ident masked, 16 bytes each).")
    print(f"Saved {QR.relative_to(HERE)} and {CREDS.relative_to(HERE)}")


if __name__ == "__main__":
    main()
