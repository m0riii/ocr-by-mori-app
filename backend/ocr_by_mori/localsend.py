"""LocalSend v2 sending (compatible with the LocalSend app).

Sending only: discover devices on the LAN, then prepare-upload +
upload one file (whole, or a single extracted PDF page). The sender
name (alias) is editable and persisted, never random. Also hosts
the no-install direct-link share (temporary token URL on the LAN).

Protocol notes (LocalSend v2):
  * Discovery: UDP multicast 224.0.0.167:53317. Devices announce
    themselves with a JSON info object (announce=true); a device that
    hears an announce answers with a POST to
    /api/localsend/v2/register on the announcer, or its own multicast
    message with announce=false. We do both halves: listen on the
    multicast group AND run a tiny HTTP register server on 53317 for
    the duration of discovery (if the port is free — if the LocalSend
    app itself is running here it owns the port, and we fall back to
    multicast + subnet scan only).
  * Fallback: a bounded scan of the local /24 subnet(s) POSTing
    /register — catches devices whose multicast is filtered.
  * Send: POST /api/localsend/v2/prepare-upload {info, files} ->
    {sessionId, files: {fileId: token}}; then POST
    /api/localsend/v2/upload?sessionId&fileId&token with raw bytes.
    401 = PIN required/wrong, 403 = receiver declined, 409 = busy,
    204 = no file accepted.
  * LocalSend defaults to HTTPS with a self-signed certificate, so
    TLS verification is off for LAN peers (same as LocalSend itself,
    which pins by fingerprint instead).
  * web.localsend.org uses WebRTC signalling, NOT this LAN protocol,
    so browser-only peers do not appear here; the native LocalSend
    app on the other device does.
"""

from __future__ import annotations

import base64
import hashlib
import http.client
import ipaddress
import json
import mimetypes
import os
import platform
import secrets
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import urllib.parse
import uuid
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from . import applog
from .paths import app_data_dir

MULTICAST_GROUP = "224.0.0.167"
PORT = 53317
DEFAULT_ALIAS = "OCR by Mori"
# Editable sender name (settings key localsend_alias, pencil icon in
# the send dialog). Fixed once set — never random per session.
_alias = DEFAULT_ALIAS
_alias_lock = threading.Lock()
_CHUNK = 256 * 1024


def get_alias() -> str:
    with _alias_lock:
        return _alias


def set_alias(alias: str | None) -> str:
    """Set the sender name; blank falls back to the default."""
    global _alias
    cleaned = " ".join(str(alias or "").split())[:40].strip()
    with _alias_lock:
        _alias = cleaned or DEFAULT_ALIAS
        return _alias


class LocalSendError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code
        self.message = message


# ------------------------------------------------------- diagnostic log
_log_lock = threading.Lock()


def _tlog(message: str) -> None:
    """Append one line to <app data>/transfer.log. Never raises:
    diagnostics must not break transfers. No tokens/file contents."""
    try:
        path = app_data_dir() / "transfer.log"
        with _log_lock:
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.exists() and path.stat().st_size > 512 * 1024:
                path.write_text("", encoding="utf-8")  # simple rotation
            stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
            with path.open("a", encoding="utf-8") as fh:
                fh.write(f"{stamp} {message}\n")
    except Exception:
        pass
    # Mirror failures into the central app log so one file tells the
    # whole story; routine discovery chatter stays in transfer.log.
    lowered = message.lower()
    if any(
        word in lowered
        for word in ("failed", "error", "unavailable", "rejected", "fallback")
    ):
        applog.error("transfer", message)


# ------------------------------------------------------------ TLS identity
# LocalSend defaults to HTTPS with a self-signed certificate, and the
# device fingerprint IS the SHA-256 of that certificate (DER). v0.9.x
# announced HTTP with a made-up fingerprint: the iOS app never listed
# this PC, and prepare-upload over HTTPS carried a fingerprint that
# did not match any certificate, so sends died as «unreachable»
# (Mori, 2026-12-15, all VPN combinations). Now we generate a real
# persistent self-signed cert on first run and announce HTTPS.
_tls_lock = threading.Lock()
_tls_identity: dict | None = None
_tls_tried = False


def _cert_fingerprint(cert_pem: Path) -> str | None:
    """Uppercase hex SHA-256 of the DER certificate (LocalSend form)."""
    try:
        text = cert_pem.read_text(encoding="utf-8", errors="replace")
        body = "".join(
            line.strip()
            for line in text.splitlines()
            if line.strip() and "-----" not in line
        )
        der = base64.b64decode(body)
        return hashlib.sha256(der).hexdigest().upper()
    except Exception:
        return None


def _generate_cert_cryptography(cert_pem: Path, key_pem: Path) -> bool:
    try:
        import datetime

        from cryptography import x509
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import rsa
        from cryptography.x509.oid import NameOID
    except Exception:
        return False
    try:
        key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        name = x509.Name(
            [x509.NameAttribute(NameOID.COMMON_NAME, DEFAULT_ALIAS)]
        )
        now = datetime.datetime.now(datetime.timezone.utc)
        cert = (
            x509.CertificateBuilder()
            .subject_name(name)
            .issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=3650))
            .add_extension(
                x509.SubjectAlternativeName(
                    [x509.DNSName("localhost"),
                     x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]
                ),
                critical=False,
            )
            .sign(key, hashes.SHA256())
        )
        cert_pem.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
        key_pem.write_bytes(
            key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.TraditionalOpenSSL,
                serialization.NoEncryption(),
            )
        )
        return True
    except Exception as exc:
        _tlog(f"cert generate (cryptography) failed: {exc!r}")
        return False


def _generate_cert_openssl(cert_pem: Path, key_pem: Path) -> bool:
    openssl = shutil.which("openssl")
    if not openssl:
        return False
    try:
        subprocess.run(
            [
                openssl, "req", "-x509", "-newkey", "rsa:2048",
                "-keyout", str(key_pem), "-out", str(cert_pem),
                "-days", "3650", "-nodes",
                "-subj", f"/CN={DEFAULT_ALIAS}",
            ],
            check=True, capture_output=True, timeout=60,
        )
        return cert_pem.is_file() and key_pem.is_file()
    except Exception as exc:
        _tlog(f"cert generate (openssl) failed: {exc!r}")
        return False


def _tls() -> dict | None:
    """{cert, key, fingerprint, context} or None (HTTP fallback)."""
    global _tls_identity, _tls_tried
    with _tls_lock:
        if _tls_tried:
            return _tls_identity
        _tls_tried = True
        try:
            folder = app_data_dir()
            folder.mkdir(parents=True, exist_ok=True)
            cert_pem = folder / "localsend-cert.pem"
            key_pem = folder / "localsend-key.pem"
            if not (cert_pem.is_file() and key_pem.is_file()):
                ok = _generate_cert_cryptography(cert_pem, key_pem)
                if not ok:
                    ok = _generate_cert_openssl(cert_pem, key_pem)
                if not ok:
                    _tlog("TLS identity unavailable; HTTP fallback")
                    return None
                _tlog("TLS identity generated")
            fingerprint = _cert_fingerprint(cert_pem)
            if not fingerprint:
                _tlog("TLS cert unreadable; HTTP fallback")
                return None
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(str(cert_pem), str(key_pem))
            # Receiver deliberately does NOT request a client cert:
            # Python ssl CERT_OPTIONAL rejects a peer's unknown
            # self-signed cert (TLSV1_ALERT_UNKNOWN_CA, verified in
            # loopback test), which would break phone -> PC. Peer
            # identity is the fingerprint in its info payload.
            ctx.verify_mode = ssl.CERT_NONE
            # Client context: present the same cert when connecting
            # OUT. Without it LocalSend (iOS) aborts the handshake
            # with TLSV13_ALERT_CERTIFICATE_REQUIRED (Mori's 0.9.3 log).
            client_ctx = ssl._create_unverified_context()  # noqa: S323
            client_ctx.load_cert_chain(str(cert_pem), str(key_pem))
            _tls_identity = {
                "cert": cert_pem,
                "key": key_pem,
                "fingerprint": fingerprint,
                "context": ctx,
                "client_context": client_ctx,
            }
            _tlog(f"TLS identity ready fingerprint={fingerprint[:16]}…")
            return _tls_identity
        except Exception as exc:
            _tlog(f"TLS identity failed: {exc!r}; HTTP fallback")
            return None


def own_protocol() -> str:
    return "https" if _tls() else "http"


def _wrap_tls(server: ThreadingHTTPServer) -> str:
    """Wrap a bound server socket in TLS; returns the protocol used."""
    identity = _tls()
    if identity is None:
        return "http"
    try:
        server.socket = identity["context"].wrap_socket(
            server.socket, server_side=True
        )
        return "https"
    except Exception as exc:
        _tlog(f"TLS wrap failed: {exc!r}; HTTP fallback")
        return "http"


def _fingerprint() -> str:
    identity = _tls()
    if identity:
        return identity["fingerprint"]
    # HTTP fallback only: stable made-up fingerprint (LocalSend's own
    # HTTP mode also uses a random hash instead of a cert hash).
    user = os.environ.get("USERNAME") or os.environ.get("USER") or ""
    seed = f"{DEFAULT_ALIAS}|{platform.node()}|{user}"
    return hashlib.sha256(seed.encode("utf-8", "replace")).hexdigest().upper()


def _is_self(info: dict) -> bool:
    fp = str(info.get("fingerprint") or "").upper()
    return bool(fp) and fp == _fingerprint().upper()


def own_info(protocol: str | None = None, announce: bool = False) -> dict:
    if protocol is None:
        protocol = own_protocol()
    return {
        "alias": get_alias(),
        "version": "2.0",
        "deviceModel": platform.system() or "Windows",
        "deviceType": "desktop",
        "fingerprint": _fingerprint(),
        "port": PORT,
        "protocol": protocol,
        "download": False,
        "announce": announce,
    }


def _device_from(info: dict, ip: str) -> dict | None:
    if not isinstance(info, dict) or not info.get("alias"):
        return None
    if _is_self(info):
        return None  # ourselves
    return {
        "alias": str(info.get("alias")),
        "ip": ip,
        "port": int(info.get("port") or PORT),
        "protocol": str(info.get("protocol") or "https"),
        "deviceType": str(info.get("deviceType") or ""),
        "deviceModel": str(info.get("deviceModel") or ""),
        "fingerprint": str(info.get("fingerprint") or ""),
        "version": str(info.get("version") or ""),
    }


# -------------------------------------------------------------- discovery
def _is_private_ipv4(ip: str) -> bool:
    parts = ip.split(".")
    if len(parts) != 4:
        return False
    try:
        a, b = int(parts[0]), int(parts[1])
    except ValueError:
        return False
    return (
        a == 10
        or (a == 172 and 16 <= b <= 31)
        or (a == 192 and b == 168)
        or (a == 100 and 64 <= b <= 127)  # CGNAT / Tailscale
    )


def _windows_interfaces() -> list[dict]:
    """All IPv4 interfaces via SIO_GET_INTERFACE_LIST, with the
    point-to-point flag that marks most VPN/TUN adapters. Empty
    list on non-Windows or any failure (caller falls back)."""
    if os.name != "nt":
        return []
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            # 64 INTERFACE_INFO entries x 76 bytes.
            raw = sock.ioctl(socket.SIO_GET_INTERFACE_LIST, b"\0" * (76 * 64))
        finally:
            sock.close()
    except (OSError, AttributeError):
        return []
    out = []
    for off in range(0, len(raw) - 75, 76):
        flags = struct.unpack_from("<I", raw, off)[0]
        ip = socket.inet_ntoa(raw[off + 8 : off + 12])
        if not flags & 0x1:  # IFF_UP
            continue
        out.append(
            {
                "ip": ip,
                "loopback": bool(flags & 0x4),
                "point_to_point": bool(flags & 0x8),
            }
        )
    return out


def _route_ipv4() -> str | None:
    """IP of the default route — the VPN adapter when a VPN is on,
    which is exactly why discovery must not rely on it alone."""
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return None


def _lan_interfaces() -> list[dict]:
    """LAN interfaces to discover/send on, best first.

    v0.9 used only the default-route IP, so with a VPN on it scanned
    the VPN subnet and never found the phone. Now every private
    interface is enumerated and point-to-point (VPN/TUN) adapters
    are dropped when a real LAN interface exists.
    """
    ifaces = _windows_interfaces()
    if not ifaces:
        seen: dict[str, dict] = {}
        route = _route_ipv4()
        if route:
            seen[route] = {"ip": route, "loopback": False,
                           "point_to_point": False}
        try:
            for info in socket.getaddrinfo(
                socket.gethostname(), None, socket.AF_INET
            ):
                ip = info[4][0]
                seen.setdefault(
                    ip, {"ip": ip, "loopback": False,
                         "point_to_point": False}
                )
        except OSError:
            pass
        ifaces = list(seen.values())
    cand = [
        i for i in ifaces
        if not i["loopback"]
        and not i["ip"].startswith(("127.", "169.254.", "0."))
        and _is_private_ipv4(i["ip"])
    ]
    lan = [i for i in cand if not i["point_to_point"]]
    if lan:
        cand = lan
    if not cand:  # no private interface: fall back to whatever exists
        cand = [
            i for i in ifaces
            if not i["loopback"] and not i["ip"].startswith("127.")
        ]

    def rank(i: dict) -> int:
        ip = i["ip"]
        if ip.startswith("192.168."):
            return 0
        if ip.startswith("10."):
            return 1
        if ip.startswith("172."):
            return 2
        return 3

    cand.sort(key=lambda i: (rank(i), i["ip"]))
    route = _route_ipv4()
    if route:  # default-route LAN first (share URL / receiver IP)
        cand.sort(key=lambda i: i["ip"] != route)
    # Dedupe, keep order.
    seen_ips: set[str] = set()
    out = []
    for i in cand:
        if i["ip"] not in seen_ips:
            seen_ips.add(i["ip"])
            out.append(i)
    return out


def _local_ipv4s() -> list[str]:
    return [i["ip"] for i in _lan_interfaces()]


def all_interfaces() -> list[dict]:
    """Every up IPv4 interface (LAN + VPN + other), for the transfer
    page IP list like the LocalSend phone app. Each entry:
    {ip, kind: "lan"|"vpn"|"other", point_to_point, private}.
    LAN interfaces (the ones discovery/send use) come first."""
    lan_ips = _local_ipv4s()
    ifaces = _windows_interfaces()
    if not ifaces:
        seen: dict[str, dict] = {}
        route = _route_ipv4()
        if route:
            seen[route] = {"ip": route, "loopback": False,
                           "point_to_point": False}
        try:
            for info in socket.getaddrinfo(
                socket.gethostname(), None, socket.AF_INET
            ):
                ip = info[4][0]
                seen.setdefault(
                    ip, {"ip": ip, "loopback": False,
                         "point_to_point": False}
                )
        except OSError:
            pass
        for ip in lan_ips:
            seen.setdefault(
                ip, {"ip": ip, "loopback": False, "point_to_point": False}
            )
        ifaces = list(seen.values())
    out: list[dict] = []
    seen_ips: set[str] = set()
    for i in ifaces:
        ip = i["ip"]
        if (
            ip in seen_ips
            or i["loopback"]
            or ip.startswith(("127.", "169.254.", "0."))
        ):
            continue
        seen_ips.add(ip)
        if ip in lan_ips:
            kind = "lan"
        elif i["point_to_point"] or not _is_private_ipv4(ip):
            kind = "vpn"
        else:
            kind = "other"
        out.append({
            "ip": ip,
            "kind": kind,
            "point_to_point": bool(i["point_to_point"]),
            "private": _is_private_ipv4(ip),
        })
    # LAN first (in discovery order), then VPN, then other.
    order = {"lan": 0, "vpn": 1, "other": 2}
    out.sort(key=lambda i: (
        order[i["kind"]],
        lan_ips.index(i["ip"]) if i["ip"] in lan_ips else 99,
        i["ip"],
    ))
    return out


def _multicast_socket(ips: list[str]) -> socket.socket | None:
    """UDP socket joined to the discovery group on EVERY LAN
    interface (joining only the default route misses the LAN when
    a VPN owns the route)."""
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM,
                             socket.IPPROTO_UDP)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("", PORT))
    except OSError:
        return None
    joined = False
    for ip in ips or ["0.0.0.0"]:
        try:
            mreq = struct.pack(
                "4s4s",
                socket.inet_aton(MULTICAST_GROUP),
                socket.inet_aton(ip),
            )
            sock.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
            joined = True
        except OSError:
            continue
    if not joined:
        sock.close()
        return None
    return sock


def _send_announce(sock: socket.socket, ips: list[str]) -> None:
    """Announce out of every LAN interface, not just the route."""
    announce = json.dumps(own_info(announce=True)).encode()
    for ip in ips or [None]:
        try:
            if ip:
                sock.setsockopt(
                    socket.IPPROTO_IP,
                    socket.IP_MULTICAST_IF,
                    socket.inet_aton(ip),
                )
            sock.sendto(announce, (MULTICAST_GROUP, PORT))
        except OSError:
            continue


class _RegisterHandler(BaseHTTPRequestHandler):
    found: dict[str, dict] = {}
    lock = threading.Lock()

    def do_POST(self):  # noqa: N802
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        if urllib.parse.urlparse(self.path).path.endswith("/register"):
            try:
                dev = _device_from(json.loads(raw or b"{}"), self.client_address[0])
            except Exception:
                dev = None
            if dev:
                with _RegisterHandler.lock:
                    _RegisterHandler.found[dev["ip"]] = dev
                _tlog(
                    f"register received from {dev['alias']}@{dev['ip']}"
                )
            body = json.dumps(own_info()).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_response(404)
            self.end_headers()

    def log_message(self, *_args):  # keep stdout for the protocol
        pass


def _scan_subnet(found: dict[str, dict], lock: threading.Lock, deadline: float) -> None:
    """POST /register to every host on each LAN /24. Bounded:
    parallel, private IPv4 only. Scanning every LAN interface (not
    just the default route) is what makes discovery work with a
    VPN on."""
    own = _local_ipv4s()
    targets: list[str] = []
    for ip in own:
        parts = ip.split(".")
        if len(parts) != 4:
            continue
        base = ".".join(parts[:3])
        targets += [f"{base}.{n}" for n in range(1, 255)]
    targets = [t for t in dict.fromkeys(targets) if t not in own]
    if not targets:
        return
    payload = json.dumps(own_info()).encode()

    def probe(ip: str) -> None:
        if time.time() > deadline:
            return
        for protocol in ("https", "http"):
            if time.time() > deadline:
                return
            try:
                conn = _connect(ip, PORT, protocol, timeout=1.1)
                conn.request(
                    "POST",
                    "/api/localsend/v2/register",
                    body=payload,
                    headers={"Content-Type": "application/json"},
                )
                resp = conn.getresponse()
                raw = resp.read()
                conn.close()
                if resp.status == 200:
                    info = json.loads(raw or b"{}")
                    # The protocol that just answered is proven;
                    # the reported one may be wrong (v0.9 send bug).
                    info["protocol"] = protocol
                    dev = _device_from(info, ip)
                    if dev:
                        with lock:
                            found.setdefault(ip, dev)
                        _tlog(f"scan register ok {ip} via {protocol}")
                    return
            except Exception:
                continue

    with ThreadPoolExecutor(max_workers=192) as pool:
        list(pool.map(probe, targets))


def discover(timeout: float = 6.0) -> list[dict]:
    """Find LocalSend devices on the LAN. Returns [] when none."""
    found: dict[str, dict] = {}
    lock = threading.Lock()
    deadline = time.time() + max(timeout, 0.5)
    ips = _local_ipv4s()
    _tlog(f"discover start ips={ips} protocol={own_protocol()}")

    # HTTP register server (devices answer our announce here).
    server = None
    _RegisterHandler.found = found
    _RegisterHandler.lock = lock
    if _receiver is not None:
        # Our own receiver owns the port; let it collect register
        # answers for this discovery instead of binding again.
        _receiver["discover"] = (found, lock)
    else:
        try:
            server = ThreadingHTTPServer(("0.0.0.0", PORT), _RegisterHandler)
            _wrap_tls(server)
            threading.Thread(target=server.serve_forever, daemon=True).start()
        except OSError:
            server = None  # LocalSend app (or something) owns the port

    # Subnet scan in parallel with multicast listening.
    scan = threading.Thread(
        target=_scan_subnet, args=(found, lock, deadline), daemon=True
    )
    scan.start()

    sock = _multicast_socket(ips)
    try:
        if sock is not None:
            _send_announce(sock, ips)
            next_announce = time.time() + 1.0
            while time.time() < deadline:
                # Keep announcing through the whole window: a phone
                # that opens LocalSend (or switches network) mid-scan
                # still hears us and answers with /register.
                if time.time() >= next_announce:
                    _send_announce(sock, ips)
                    next_announce = time.time() + 1.0
                sock.settimeout(
                    max(0.05, min(deadline, next_announce) - time.time())
                )
                try:
                    data, addr = sock.recvfrom(65535)
                except socket.timeout:
                    continue
                except OSError:
                    break
                try:
                    dev = _device_from(json.loads(data), addr[0])
                except Exception:
                    dev = None
                if dev:
                    with lock:
                        found.setdefault(dev["ip"], dev)
    finally:
        if sock is not None:
            sock.close()
        scan.join(timeout=max(0.0, deadline - time.time()) + 0.5)
        if _receiver is not None:
            _receiver.pop("discover", None)
        if server is not None:
            server.shutdown()
            server.server_close()
    with lock:
        devices = sorted(found.values(), key=lambda d: d["alias"].lower())
    _tlog(
        "discover done found="
        + ",".join(
            f"{d['alias']}@{d['ip']}:{d['port']}/{d['protocol']}"
            for d in devices
        )
    )
    return devices


# ---------------------------------------------------------------- sending
def _source_for(ip: str) -> str | None:
    """LAN address to send from when talking to `ip`.

    Without an explicit source, Windows picks by routing table — with
    a VPN owning the default route, the connection to the phone can
    leave from the VPN address, so the phone registers/replies to an
    address it cannot reach and this PC never shows up on it (seen
    2026-12-15: PC found iPhone 192.168.1.101, phone never listed
    «Desktop Mori» 192.168.1.102). Binding to the interface that
    shares the target's /24 keeps the whole exchange on the LAN.
    """
    target = ip.split(".")
    if len(target) != 4:
        return None
    for local in _local_ipv4s():
        if local == ip:
            continue
        if local.split(".")[:3] == target[:3]:
            return local
    return None


def _connect(ip: str, port: int, protocol: str, timeout: float = 10.0):
    source = _source_for(ip)
    source_address = (source, 0) if source else None
    if protocol == "https":
        identity = _tls()
        ctx = identity["client_context"] if identity else ssl._create_unverified_context()  # noqa: S323 - LAN self-signed, mTLS client cert
        return http.client.HTTPSConnection(
            ip, port, timeout=timeout, context=ctx,
            source_address=source_address,
        )
    return http.client.HTTPConnection(
        ip, port, timeout=timeout, source_address=source_address
    )


def extract_pdf_page(src: Path, page: int, dest_dir: Path | None = None) -> Path:
    """Copy one page of a PDF into its own PDF: <stem>-page-<N>.pdf."""
    from . import engine

    dest_dir = dest_dir or Path(tempfile.mkdtemp(prefix="ocr-by-mori-send-"))
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / f"{src.stem}-page-{page}.pdf"
    with engine.PDFIUM_LOCK:
        import pypdfium2 as pdfium

        doc = pdfium.PdfDocument(str(src))
        try:
            pages = len(doc)
            if not 1 <= page <= pages:
                raise LocalSendError(
                    "page_out_of_range",
                    f"صفحهٔ {page} وجود ندارد؛ فایل {pages} صفحه دارد.",
                )
            out = pdfium.PdfDocument.new()
            try:
                out.import_pages(doc, [page - 1])
                out.save(str(dest))
            finally:
                out.close()
        finally:
            doc.close()
    return dest


def _prepare_and_upload_many(
    ip: str,
    port: int,
    protocol: str,
    items: list[tuple[Path, str]],
    pin: str | None,
    progress_cb,
) -> None:
    """items: [(path, display_name)]. One prepare, then each upload.
    progress_cb(sent_total, grand_total)."""
    metas = {}
    ids = {}
    grand = 0
    for send_path, display_name in items:
        size = send_path.stat().st_size
        grand += size
        file_id = uuid.uuid4().hex
        ids[file_id] = (send_path, display_name, size)
        metas[file_id] = {
            "id": file_id,
            "fileName": display_name,
            "size": size,
            "fileType": mimetypes.guess_type(display_name)[0]
            or "application/octet-stream",
        }
    body = json.dumps(
        {"info": own_info(protocol=protocol), "files": metas}
    ).encode()
    path = "/api/localsend/v2/prepare-upload"
    if pin:
        path += "?pin=" + urllib.parse.quote(pin)
    conn = _connect(ip, port, protocol, timeout=8)
    try:
        conn.connect()  # fast fail -> protocol fallback stays quick
        if conn.sock is not None:
            conn.sock.settimeout(60)  # receiver may ask its user first
        conn.request(
            "POST", path, body=body, headers={"Content-Type": "application/json"}
        )
        resp = conn.getresponse()
        raw = resp.read()
    finally:
        conn.close()
    _tlog(f"prepare-upload {protocol}://{ip}:{port} status={resp.status}")
    if resp.status == 401:
        raise LocalSendError("pin_required", "دستگاه مقصد PIN می‌خواهد.")
    if resp.status == 403:
        raise LocalSendError("rejected", "دستگاه مقصد ارسال را رد کرد.")
    if resp.status == 409:
        raise LocalSendError("busy", "دستگاه مقصد مشغول دریافت دیگری است.")
    if resp.status == 204:
        raise LocalSendError("rejected", "دستگاه مقصد فایل را قبول نکرد.")
    if resp.status != 200:
        raise LocalSendError(
            f"http_{resp.status}", f"دستگاه مقصد خطا داد ({resp.status})."
        )
    try:
        session = json.loads(raw or b"{}")
        session_id = session["sessionId"]
        tokens = session["files"]
    except Exception as exc:
        raise LocalSendError("bad_response", "پاسخ دستگاه مقصد نامعتبر بود.") from exc

    sent_total = 0
    for file_id, (send_path, display_name, size) in ids.items():
        token = tokens.get(file_id)
        if not token:
            continue  # receiver accepted only some files
        query = urllib.parse.urlencode(
            {"sessionId": session_id, "fileId": file_id, "token": token}
        )
        conn = _connect(ip, port, protocol, timeout=8)
        try:
            conn.connect()
            if conn.sock is not None:
                conn.sock.settimeout(60)
            conn.putrequest("POST", f"/api/localsend/v2/upload?{query}")
            conn.putheader("Content-Type", "application/octet-stream")
            conn.putheader("Content-Length", str(size))
            conn.endheaders()
            with open(send_path, "rb") as fh:
                while True:
                    chunk = fh.read(_CHUNK)
                    if not chunk:
                        break
                    conn.send(chunk)
                    sent_total += len(chunk)
                    if progress_cb:
                        progress_cb(sent_total, grand)
            resp = conn.getresponse()
            resp.read()
        finally:
            conn.close()
        if resp.status != 200:
            raise LocalSendError(
                f"http_{resp.status}", f"ارسال ناموفق بود ({resp.status})."
            )


def _send_items(ip, port, protocol, items, pin, progress_cb) -> dict:
    # Reported protocol first, then the other: discovery can report
    # https for an http-only peer (or vice versa) and v0.9 then
    # failed with «وصل نشد» without ever trying the second one.
    protocols = (
        [protocol, "http" if protocol == "https" else "https"]
        if protocol in ("https", "http")
        else ["https", "http"]
    )
    errors: list[str] = []
    for proto in protocols:
        _tlog(
            f"send attempt {proto}://{ip}:{int(port or PORT)} "
            f"files={len(items)}"
        )
        try:
            _prepare_and_upload_many(
                ip, int(port or PORT), proto, items, pin, progress_cb
            )
            _tlog(f"send ok {proto}://{ip}:{int(port or PORT)}")
            return {
                "sent": True,
                "files": [name for _p, name in items],
                "size": sum(p.stat().st_size for p, _n in items),
            }
        except LocalSendError as exc:
            _tlog(f"send rejected {proto}://{ip}: {exc.code} {exc.message}")
            raise
        except (OSError, http.client.HTTPException) as exc:
            errors.append(f"{proto}: {exc!r}")
            _tlog(f"send failed {proto}://{ip}: {exc!r}")
            continue
    detail = " | ".join(errors)
    raise LocalSendError(
        "unreachable",
        "به دستگاه مقصد وصل نشد؛ مطمئن شوید برنامه روی آن باز است "
        f"و هر دو روی یک شبکه‌اند. [{detail}]",
    )


def send_files(ip, port, protocol, paths, pin=None, progress_cb=None) -> dict:
    """Send several whole files in one session (transfer page)."""
    items = []
    for raw in paths or []:
        src = Path(raw)
        if not src.is_file():
            raise LocalSendError("not_found", f"فایل پیدا نشد: {src.name}")
        items.append((src, src.name))
    if not items:
        raise LocalSendError("no_files", "فایلی برای ارسال انتخاب نشده است.")
    return _send_items(ip, port, protocol, items, pin, progress_cb)


def send_file(
    ip: str,
    port: int,
    protocol: str,
    path: str,
    page: int | None = None,
    pin: str | None = None,
    progress_cb=None,
) -> dict:
    """Send a whole file, or one extracted PDF page when page given."""
    src = Path(path)
    if not src.exists():
        raise LocalSendError("not_found", "فایل پیدا نشد.")
    send_path, display_name = src, src.name
    tmp_dir = None
    if page:
        if src.suffix.lower() != ".pdf":
            raise LocalSendError("not_pdf", "جدا کردن صفحه فقط برای PDF است.")
        try:
            send_path = extract_pdf_page(src, int(page))
        except LocalSendError:
            raise
        except Exception as exc:
            raise LocalSendError(
                "extract_failed", f"جدا کردن صفحه ناموفق بود: {exc}"
            ) from exc
        display_name = send_path.name
        tmp_dir = send_path.parent
    try:
        result = _send_items(
            ip, port, protocol, [(send_path, display_name)], pin, progress_cb
        )
        return {
            "sent": True,
            "fileName": display_name,
            "size": send_path.stat().st_size,
            "page": int(page) if page else None,
        }
    finally:
        if tmp_dir is not None:
            try:
                send_path.unlink(missing_ok=True)
                tmp_dir.rmdir()
            except OSError:
                pass


# ------------------------------------------------------- direct link share
# No-install alternative: a temporary HTTP server on the LAN serving
# one file (or one extracted PDF page) at an unguessable token URL.
# The receiver just opens the link in any browser and downloads.
# Auto-stops after the first completed download, after 10 minutes,
# or when the UI closes the send dialog (share_stop).
SHARE_TTL_SECONDS = 600
_share_lock = threading.Lock()
_share: dict | None = None


class _ShareServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class _ShareHandler(BaseHTTPRequestHandler):
    def _serve(self, head_only: bool) -> None:
        server = self.server  # _ShareServer with share_* attributes
        parts = urllib.parse.unquote(
            urllib.parse.urlparse(self.path).path
        ).strip("/").split("/")
        if not parts or not secrets.compare_digest(parts[0], server.share_token):  # type: ignore[attr-defined]
            self.send_response(404)
            self.end_headers()
            return
        path: Path = server.share_path  # type: ignore[attr-defined]
        name: str = server.share_name  # type: ignore[attr-defined]
        try:
            size = path.stat().st_size
        except OSError:
            self.send_response(404)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header(
            "Content-Type",
            mimetypes.guess_type(name)[0] or "application/octet-stream",
        )
        self.send_header("Content-Length", str(size))
        self.send_header(
            "Content-Disposition",
            "attachment; filename*=UTF-8''" + urllib.parse.quote(name),
        )
        self.end_headers()
        if head_only:
            return
        completed = False
        try:
            with open(path, "rb") as fh:
                while True:
                    chunk = fh.read(_CHUNK)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            self.wfile.flush()
            completed = True
        except (OSError, ConnectionError):
            completed = False  # receiver cancelled; keep link alive
        if completed:
            # Stop from another thread: shutdown()/server_close()
            # must not run inside a handler thread.
            threading.Timer(0.5, stop_share).start()

    def do_GET(self):  # noqa: N802
        self._serve(head_only=False)

    def do_HEAD(self):  # noqa: N802
        self._serve(head_only=True)

    def log_message(self, *_args):  # keep stdout for the protocol
        pass


def stop_share() -> bool:
    """Stop the direct-link server (if any) and clean temp files."""
    global _share
    with _share_lock:
        share, _share = _share, None
    if not share:
        return False
    timer = share.get("timer")
    if timer is not None:
        timer.cancel()
    server = share["server"]
    try:
        server.shutdown()
        server.server_close()
    except Exception:
        pass
    tmp_dir = share.get("tmp_dir")
    if tmp_dir is not None:
        try:
            share["path"].unlink(missing_ok=True)
            tmp_dir.rmdir()
        except OSError:
            pass
    return True


def start_share(
    path: str, page: int | None = None, ttl: float = SHARE_TTL_SECONDS
) -> dict:
    """Serve a file (or one PDF page) at a token URL on the LAN.

    Returns {url, ip, port, fileName, size, page, expires_in}.
    Only one share at a time; starting a new one stops the old.
    """
    global _share
    src = Path(path)
    if not src.exists():
        raise LocalSendError("not_found", "فایل پیدا نشد.")
    stop_share()
    share_path, display_name, tmp_dir = src, src.name, None
    if page:
        if src.suffix.lower() != ".pdf":
            raise LocalSendError("not_pdf", "جدا کردن صفحه فقط برای PDF است.")
        try:
            share_path = extract_pdf_page(src, int(page))
        except LocalSendError:
            raise
        except Exception as exc:
            raise LocalSendError(
                "extract_failed", f"جدا کردن صفحه ناموفق بود: {exc}"
            ) from exc
        display_name = share_path.name
        tmp_dir = share_path.parent
    ips = _local_ipv4s()
    ip = ips[0] if ips else "127.0.0.1"
    token = secrets.token_urlsafe(24)
    try:
        server = _ShareServer(("0.0.0.0", 0), _ShareHandler)
    except OSError as exc:
        if tmp_dir is not None:
            share_path.unlink(missing_ok=True)
            tmp_dir.rmdir()
        raise LocalSendError(
            "share_failed", f"لینک مستقیم ساخته نشد: {exc}"
        ) from exc
    port = server.server_address[1]
    server.share_token = token  # type: ignore[attr-defined]
    server.share_path = share_path  # type: ignore[attr-defined]
    server.share_name = display_name  # type: ignore[attr-defined]
    timer = threading.Timer(max(ttl, 1.0), stop_share)
    timer.daemon = True
    with _share_lock:
        _share = {
            "server": server,
            "path": share_path,
            "tmp_dir": tmp_dir,
            "timer": timer,
        }
    threading.Thread(target=server.serve_forever, daemon=True).start()
    timer.start()
    url = (
        f"http://{ip}:{port}/{token}/"
        + urllib.parse.quote(display_name)
    )
    return {
        "url": url,
        "ip": ip,
        "port": port,
        "fileName": display_name,
        "size": share_path.stat().st_size,
        "page": int(page) if page else None,
        "expires_in": int(ttl),
    }


# ---------------------------------------------------------------- receiving
# Permanent receiver while the app is open (v0.9 transfer page): the
# same LocalSend v2 protocol, so another OCR by Mori or the LocalSend
# app on a phone/PC can send here. Every incoming request asks the
# user first (ask_cb blocks the HTTP thread until the UI decides).
_receiver_lock = threading.Lock()
_receiver: dict | None = None


def _safe_name(name: str) -> str:
    name = Path(str(name or "file")).name.strip() or "file"
    for ch in '<>:"/\\|?*':
        name = name.replace(ch, "_")
    return name[:180]


def _unique_path(folder: Path, name: str) -> Path:
    dest = folder / name
    if not dest.exists():
        return dest
    stem, suffix = dest.stem, dest.suffix
    for n in range(1, 1000):
        cand = folder / f"{stem} ({n}){suffix}"
        if not cand.exists():
            return cand
    return folder / f"{stem}-{secrets.token_hex(3)}{suffix}"


class _ReceiverHandler(BaseHTTPRequestHandler):
    server_version = "OCRByMori/0.9.2"

    def log_message(self, *_args):
        pass

    def _json(self, code: int, obj: dict) -> None:
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict:
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            return json.loads(raw or b"{}")
        except Exception:
            return {}

    def do_GET(self):  # noqa: N802
        if urllib.parse.urlparse(self.path).path.endswith("/info"):
            self._json(200, own_info())
        else:
            self._json(404, {"error": "not found"})

    def do_POST(self):  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        path = parsed.path
        state = self.server.state  # type: ignore[attr-defined]
        if path.endswith("/register"):
            info = self._read_json()
            _tlog(
                f"receiver register from {info.get('alias')}@"
                f"{self.client_address[0]} protocol={info.get('protocol')}"
            )
            disc = state.get("discover")
            if disc:
                found, lock = disc
                dev = _device_from(info, self.client_address[0])
                if dev:
                    with lock:
                        found.setdefault(dev["ip"], dev)
            self._json(200, own_info())
            return
        if path.endswith("/prepare-upload"):
            _tlog(f"receiver prepare-upload from {self.client_address[0]}")
            self._prepare(state)
            return
        if path.endswith("/upload"):
            self._upload(state, urllib.parse.parse_qs(parsed.query))
            return
        if path.endswith("/cancel"):
            self._json(200, {})
            return
        self._json(404, {"error": "not found"})

    def _prepare(self, state: dict) -> None:
        body = self._read_json()
        info = body.get("info") or {}
        files_in = body.get("files") or {}
        if not isinstance(files_in, dict):
            self._json(400, {"error": "bad files"})
            return
        files = []
        for fid, meta in files_in.items():
            if not isinstance(meta, dict):
                continue
            try:
                size = max(0, int(meta.get("size") or 0))
            except (TypeError, ValueError):
                self._json(400, {"error": "bad size"})
                return
            files.append({
                "id": str(meta.get("id") or fid),
                "fileName": _safe_name(meta.get("fileName") or "file"),
                "size": size,
                "fileType": str(meta.get("fileType") or ""),
            })
        if not files:
            self._json(400, {"error": "no files"})
            return
        with state["lock"]:
            if state["busy"]:
                self._json(409, {"error": "busy"})
                return
            state["busy"] = True
        try:
            decision = state["ask_cb"](
                {
                    "alias": str(info.get("alias") or "دستگاه ناشناس"),
                    "ip": self.client_address[0],
                    "deviceType": str(info.get("deviceType") or ""),
                },
                files,
            ) or {}
        except Exception:
            decision = {}
        if not decision.get("accept"):
            with state["lock"]:
                state["busy"] = False
            self._json(403, {"error": "declined"})
            return
        save_dir = Path(decision.get("save_dir") or state["default_dir"])
        try:
            save_dir.mkdir(parents=True, exist_ok=True)
        except OSError:
            with state["lock"]:
                state["busy"] = False
            self._json(500, {"error": "save folder unavailable"})
            return
        session_id = uuid.uuid4().hex
        tokens = {}
        session_files = {}
        for f in files:
            token = secrets.token_urlsafe(24)
            tokens[f["id"]] = token
            session_files[f["id"]] = {**f, "token": token, "done": False}
        with state["lock"]:
            state["sessions"][session_id] = {
                "files": session_files,
                "save_dir": str(save_dir),
                "total": sum(f["size"] for f in files),
                "received": 0,
                "sender": str(info.get("alias") or ""),
            }
        self._json(200, {"sessionId": session_id, "files": tokens})

    def _upload(self, state: dict, query: dict) -> None:
        session_id = (query.get("sessionId") or [""])[0]
        file_id = (query.get("fileId") or [""])[0]
        token = (query.get("token") or [""])[0]
        with state["lock"]:
            session = state["sessions"].get(session_id)
            meta = session["files"].get(file_id) if session else None
            if not meta or meta["token"] != token or meta["done"]:
                self._json(403, {"error": "invalid session"})
                return
            meta["done"] = True
            save_dir = Path(session["save_dir"])
        dest = _unique_path(save_dir, meta["fileName"])
        remaining = int(self.headers.get("Content-Length") or meta["size"])
        written = 0
        try:
            with open(dest, "wb") as fh:
                while remaining > 0:
                    chunk = self.rfile.read(min(_CHUNK, remaining))
                    if not chunk:
                        break
                    fh.write(chunk)
                    written += len(chunk)
                    remaining -= len(chunk)
                    with state["lock"]:
                        session["received"] += len(chunk)
                        received, total = session["received"], session["total"]
                    if state["progress_cb"]:
                        state["progress_cb"](received, total, meta["fileName"])
        except OSError as exc:
            dest.unlink(missing_ok=True)
            self._json(500, {"error": str(exc)})
            self._cancel(state, session_id)
            return
        expected = int(self.headers.get("Content-Length") or meta["size"])
        if written != expected or (meta["size"] and written != meta["size"]):
            dest.unlink(missing_ok=True)
            _tlog(f"upload incomplete {meta['fileName']}: {written}/{expected}")
            self._json(500, {"error": "incomplete upload"})
            self._cancel(state, session_id)
            return
        if state["done_cb"]:
            state["done_cb"]({
                "fileName": dest.name,
                "path": str(dest),
                "size": written,
                "sender": session["sender"],
            })
        self._json(200, {})
        self._finish(state, session_id)

    def _cancel(self, state: dict, session_id: str) -> None:
        with state["lock"]:
            state["sessions"].pop(session_id, None)
            state["busy"] = False

    def _finish(self, state: dict, session_id: str) -> None:
        with state["lock"]:
            session = state["sessions"].get(session_id)
            if session and all(f["done"] for f in session["files"].values()):
                state["sessions"].pop(session_id, None)
                state["busy"] = False


_announce_wake = threading.Event()


def announce_now() -> None:
    """Wake the announce loop to re-announce immediately (transfer
    dialog opened / manual refresh), instead of waiting for the
    next 5 s tick."""
    _announce_wake.set()


def _announce_loop(state: dict) -> None:
    """Listen for discovery announces and answer by registering with
    the announcer, so senders see this device with its fixed alias.
    Joins/announces on every LAN interface and re-joins every 30 s,
    so toggling a VPN does not require reopening the app."""
    while not state["stop"].is_set():
        ips = _local_ipv4s()
        sock = _multicast_socket(ips)
        if sock is None:
            state["stop"].wait(5)
            continue
        sock.settimeout(1.0)
        _send_announce(sock, ips)
        _tlog(f"announce sent ips={ips} protocol={own_protocol()}")
        rejoin_at = time.time() + 30
        next_announce = time.time() + 5
        try:
            while not state["stop"].is_set() and time.time() < rejoin_at:
                if _local_ipv4s() != ips:
                    break  # VPN toggled: rejoin on the new interfaces now
                # Re-announce every few seconds, not just on rejoin:
                # a phone that opens its Send tab (or switches back to
                # the home network in its IP list) should see this PC
                # within seconds, not up to half a minute later.
                if time.time() >= next_announce or _announce_wake.is_set():
                    _announce_wake.clear()
                    _send_announce(sock, ips)
                    next_announce = time.time() + 5
                try:
                    data, addr = sock.recvfrom(65535)
                except socket.timeout:
                    continue
                except OSError:
                    break  # stale socket (interface gone): rejoin fresh
                try:
                    info = json.loads(data)
                except Exception:
                    continue
                if not isinstance(info, dict) or _is_self(info):
                    continue
                if not info.get("announce"):
                    continue
                try:
                    reply = json.dumps(own_info(announce=False)).encode()
                    for ip in ips or [None]:
                        if ip:
                            sock.setsockopt(
                                socket.IPPROTO_IP,
                                socket.IP_MULTICAST_IF,
                                socket.inet_aton(ip),
                            )
                        sock.sendto(reply, (MULTICAST_GROUP, PORT))
                except OSError:
                    pass
                # Answer: POST /register to the announcer with our info.
                port = int(info.get("port") or PORT)
                protocol = str(info.get("protocol") or "http")
                payload = json.dumps(own_info()).encode()
                protocols = (
                    [protocol, "http" if protocol == "https" else "https"]
                    if protocol in ("http", "https")
                    else ["http", "https"]
                )
                for proto in protocols:
                    try:
                        conn = _connect(addr[0], port, proto, timeout=3)
                        conn.request(
                            "POST", "/api/localsend/v2/register", body=payload,
                            headers={"Content-Type": "application/json"},
                        )
                        resp = conn.getresponse()
                        resp.read()
                        conn.close()
                        _tlog(
                            f"register answer to {addr[0]} via {proto} "
                            f"status={resp.status}"
                        )
                        break
                    except Exception as exc:
                        _tlog(
                            f"register answer to {addr[0]} via {proto} "
                            f"failed: {exc!r}"
                        )
                        continue
        finally:
            sock.close()


def start_receiver(ask_cb, progress_cb=None, done_cb=None,
                   default_dir: str | None = None) -> dict:
    """Start the permanent receiver. Returns {listening, alias, ips}
    or {listening: False, error} when the port is taken (e.g. the
    LocalSend app itself is running on this PC)."""
    global _receiver
    with _receiver_lock:
        if _receiver is not None:
            return {"listening": True, "alias": get_alias(),
                    "ips": _local_ipv4s(), "interfaces": all_interfaces(),
                    "port": PORT,
                    "protocol": _receiver.get("protocol", own_protocol())}
        if not default_dir:
            default_dir = str(Path.home() / "Downloads" / "Documents OCR")
        state = {
            "ask_cb": ask_cb,
            "progress_cb": progress_cb,
            "done_cb": done_cb,
            "default_dir": default_dir,
            "sessions": {},
            "busy": False,
            "lock": threading.Lock(),
            "stop": threading.Event(),
        }
        server = ThreadingHTTPServer(("0.0.0.0", PORT), _ReceiverHandler)
        protocol = _wrap_tls(server)
        state["protocol"] = protocol
        _tlog(f"receiver listening port={PORT} protocol={protocol}")
        server.daemon_threads = True
        server.state = state  # type: ignore[attr-defined]
        state["server"] = server
        _receiver = state
    threading.Thread(target=server.serve_forever, daemon=True).start()
    threading.Thread(target=_announce_loop, args=(state,), daemon=True).start()
    return {"listening": True, "alias": get_alias(),
            "ips": _local_ipv4s(), "interfaces": all_interfaces(),
            "port": PORT, "protocol": state.get("protocol", own_protocol())}


def receiver_status() -> dict:
    return {
        "listening": _receiver is not None,
        "alias": get_alias(),
        "ips": _local_ipv4s(),
        "interfaces": all_interfaces(),
        "port": PORT,
        "protocol": (_receiver or {}).get("protocol", own_protocol()),
    }
