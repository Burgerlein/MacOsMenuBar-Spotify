#!/usr/bin/env python3
"""
Wegwerf-Spike. Beantwortet eine Frage: Funktionieren die Player-Endpoints
mit einer frischen Development-Mode-App?

Nichts hiervon wandert in die App. Einziges bleibendes Artefakt sind die
Fixtures unter Tests/Fixtures/.

Aufruf:
    python3 -I spike/probe.py            # Schritte 1-5
    python3 -I spike/probe.py --rate     # zusaetzlich Ratenbudget messen
"""

import base64
import hashlib
import http.server
import json
import os
import pathlib
import secrets
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
FIXTURES = ROOT / "Tests" / "Fixtures"
PORT = 38402
REDIRECT = f"http://127.0.0.1:{PORT}/callback"
SCOPES = (
    "user-read-playback-state user-modify-playback-state "
    "user-read-currently-playing user-library-read user-library-modify"
)

ergebnisse = []


def notiere(schritt, ok, detail):
    ergebnisse.append((schritt, ok, detail))
    zeichen = "OK  " if ok else "FEHL"
    print(f"  [{zeichen}] {schritt}: {detail}", flush=True)


def lies_env():
    env = {}
    pfad = ROOT / ".env"
    if not pfad.exists():
        sys.exit(f"Keine .env unter {pfad}")
    for zeile in pfad.read_text().splitlines():
        zeile = zeile.strip()
        if not zeile or zeile.startswith("#") or "=" not in zeile:
            continue
        k, _, v = zeile.partition("=")
        env[k.strip()] = v.strip().strip("'\"")
    if not env.get("SPOTIFY_CLIENT_ID"):
        sys.exit("SPOTIFY_CLIENT_ID fehlt oder ist leer in .env")
    return env


def pkce():
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(64)).decode().rstrip("=")
    digest = hashlib.sha256(verifier.encode()).digest()
    challenge = base64.urlsafe_b64encode(digest).decode().rstrip("=")
    return verifier, challenge


def hole_code(auth_url):
    """Browser oeffnen, auf den Rueckruf lauschen, Code einsammeln."""
    fach = {}
    fertig = threading.Event()

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            fach.update({k: v[0] for k, v in q.items()})
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            text = "Geschafft. Du kannst dieses Fenster schliessen."
            if "error" in fach:
                text = f"Fehlgeschlagen: {fach['error']}"
            self.wfile.write(f"<html><body style='font:16px -apple-system;padding:3em'>"
                             f"{text}</body></html>".encode())
            fertig.set()

        def log_message(self, *a):
            pass

    try:
        server = http.server.HTTPServer(("127.0.0.1", PORT), Handler)
    except OSError as e:
        sys.exit(f"Port {PORT} ist belegt ({e}). Blockierenden Prozess beenden und neu starten.")

    threading.Thread(target=server.serve_forever, daemon=True).start()
    print(f"\n  Browser oeffnet sich. Bitte bei Spotify bestaetigen.\n"
          f"  Falls nicht, diese Adresse selbst oeffnen:\n  {auth_url}\n", flush=True)
    subprocess.run(["open", auth_url], check=False)

    if not fertig.wait(timeout=180):
        server.shutdown()
        sys.exit("Keine Antwort binnen 3 Minuten. Abbruch.")
    server.shutdown()

    if "error" in fach:
        sys.exit(f"Spotify meldet: {fach['error']}")
    return fach["code"], fach.get("state")


def post_form(url, felder):
    daten = urllib.parse.urlencode(felder).encode()
    req = urllib.request.Request(url, data=daten,
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    with urllib.request.urlopen(req) as r:
        return json.load(r)


def ruf_ab(methode, pfad, token, körper=None):
    """Gibt (status, headers, rohtext) zurueck. Wirft nicht bei 4xx/5xx."""
    url = f"https://api.spotify.com{pfad}"
    daten = json.dumps(körper).encode() if körper is not None else None
    req = urllib.request.Request(url, data=daten, method=methode)
    req.add_header("Authorization", f"Bearer {token}")
    if daten:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req) as r:
            return r.status, dict(r.headers), r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read().decode()
    except urllib.error.URLError as e:
        return 0, {}, str(e)


def anonymisiere(rohtext):
    """Gerätenamen und Nutzer-IDs durch Platzhalter ersetzen."""
    if not rohtext:
        return rohtext
    try:
        d = json.loads(rohtext)
    except json.JSONDecodeError:
        return rohtext

    def gehe(o):
        if isinstance(o, dict):
            # Ein Geraet erkennt man an dieser Feldkombination, nicht am Typ.
            if {"id", "is_active", "name", "supports_volume"} <= o.keys():
                o["name"] = {"Computer": "Test-Computer",
                             "Smartphone": "Test-Smartphone"}.get(o.get("type"), "Test-Geraet")
                o["id"] = "device" + str(abs(hash(o.get("id") or "")) % 1000)
            if "email" in o:
                o["email"] = "redacted@example.com"
            for v in o.values():
                gehe(v)
        elif isinstance(o, list):
            for x in o:
                gehe(x)

    gehe(d)
    return json.dumps(d, indent=2, ensure_ascii=False)


def schreibe_fixture(name, rohtext):
    FIXTURES.mkdir(parents=True, exist_ok=True)
    (FIXTURES / name).write_text(anonymisiere(rohtext) or "")
    print(f"       -> Tests/Fixtures/{name}", flush=True)


def miss_ratenbudget(token):
    print("\n  Schritt 6: Ratenbudget messen (laeuft bis zum ersten 429, max. 5 Minuten)", flush=True)
    start = time.time()
    n = 0
    while time.time() - start < 300:
        status, headers, _ = ruf_ab("GET", "/v1/me/player?additional_types=episode", token)
        n += 1
        if status == 429:
            notiere("Ratenbudget", True,
                    f"429 nach {n} Aufrufen in {time.time()-start:.0f}s, "
                    f"Retry-After={headers.get('Retry-After','?')}")
            return
        time.sleep(1)
    notiere("Ratenbudget", True, f"kein 429 nach {n} Aufrufen in 300s — Budget reichlich")


def main():
    rate = "--rate" in sys.argv
    env = lies_env()
    client_id = env["SPOTIFY_CLIENT_ID"]

    print("\nSpike: Spotify Development Mode\n" + "=" * 50, flush=True)

    # Schritt 1: PKCE-Login
    verifier, challenge = pkce()
    state = secrets.token_urlsafe(16)
    auth_url = "https://accounts.spotify.com/authorize?" + urllib.parse.urlencode({
        "client_id": client_id, "response_type": "code", "redirect_uri": REDIRECT,
        "code_challenge_method": "S256", "code_challenge": challenge,
        "state": state, "scope": SCOPES,
    })
    zwischen = ROOT / "spike" / ".tokens.json"
    token = None
    if zwischen.exists():
        alt = json.loads(zwischen.read_text())
        if alt.get("gueltig_bis", 0) > time.time() + 60:
            token = alt["access_token"]
            notiere("1 PKCE-Login", True,
                    f"uebersprungen — Token aus vorigem Lauf, noch "
                    f"{int(alt['gueltig_bis'] - time.time())}s gueltig")

    if token is None:
        code, zurueck_state = hole_code(auth_url)
        if zurueck_state != state:
            sys.exit("state stimmt nicht ueberein — Abbruch.")
        tok = post_form("https://accounts.spotify.com/api/token", {
            "grant_type": "authorization_code", "code": code, "redirect_uri": REDIRECT,
            "client_id": client_id, "code_verifier": verifier,
        })
        token = tok["access_token"]
        zwischen.write_text(json.dumps({
            "access_token": token,
            "gueltig_bis": time.time() + int(tok.get("expires_in", 3600)),
        }))
        zwischen.chmod(0o600)
        notiere("1 PKCE-Login", True,
                f"Token erhalten, gueltig {tok.get('expires_in')}s, "
                f"Refresh-Token {'ja' if tok.get('refresh_token') else 'NEIN'}")

    # Schritt 2: Zustand lesen
    s1, _, roh1 = ruf_ab("GET", "/v1/me/player?additional_types=episode", token)
    notiere("2a GET /me/player (mit additional_types)", s1 in (200, 204), f"HTTP {s1}")
    if s1 == 200:
        schreibe_fixture("playback-raw.json", roh1)
    s2, _, _ = ruf_ab("GET", "/v1/me/player", token)
    notiere("2b GET /me/player (ohne)", s2 in (200, 204), f"HTTP {s2}")

    sg, _, rohg = ruf_ab("GET", "/v1/me/player/devices", token)
    notiere("2c GET /me/player/devices", sg == 200, f"HTTP {sg}")
    if sg == 200:
        schreibe_fixture("devices.json", rohg)

    # Schritt 3: Steuern
    s3, _, roh3 = ruf_ab("PUT", "/v1/me/player/pause", token)
    notiere("3 PUT /me/player/pause", s3 in (200, 202, 204),
            f"HTTP {s3}" + (f" — {roh3[:120]}" if s3 >= 400 else ""))
    if s3 in (200, 202, 204):
        time.sleep(1)
        ruf_ab("PUT", "/v1/me/player/play", token)   # wieder anschalten

    # Schritt 4+5: Bibliothek
    uri = None
    if s1 == 200:
        try:
            d = json.loads(roh1)
            if (d.get("item") or {}).get("type") == "track":
                uri = d["item"]["uri"]
                tid = d["item"]["id"]
        except (json.JSONDecodeError, KeyError):
            pass

    if uri:
        q = urllib.parse.quote(uri)
        s4, _, roh4 = ruf_ab("PUT", f"/v1/me/library?uris={q}", token)
        notiere("4 PUT /me/library?uris= (Query)", s4 in (200, 201, 202, 204),
                f"HTTP {s4}" + (f" — {roh4[:120]}" if s4 >= 400 else ""))
        if s4 >= 400:   # Rueckfall: uris im Body
            s4b, _, roh4b = ruf_ab("PUT", "/v1/me/library", token, {"uris": [uri]})
            notiere("4b PUT /me/library (Body)", s4b in (200, 201, 202, 204),
                    f"HTTP {s4b}" + (f" — {roh4b[:120]}" if s4b >= 400 else ""))
        else:           # aufraeumen: wieder entfernen, war nur ein Test
            sd, _, _ = ruf_ab("DELETE", f"/v1/me/library?uris={q}", token)
            notiere("4c DELETE /me/library?uris= (aufgeraeumt)",
                    sd in (200, 202, 204), f"HTTP {sd}")
        s5a, _, roh5a = ruf_ab("GET", f"/v1/me/tracks/contains?ids={tid}", token)
        notiere("5a GET /me/tracks/contains (Batch, evtl. gestrichen)",
                s5a == 200, f"HTTP {s5a}" + (f" — {roh5a[:80]}" if s5a == 200 else ""))
        s5b, _, roh5b = ruf_ab("GET", f"/v1/me/library/contains?uris={urllib.parse.quote(uri)}", token)
        notiere("5b GET /me/library/contains (generisch)",
                s5b == 200, f"HTTP {s5b}" + (f" — {roh5b[:80]}" if s5b == 200 else ""))
    else:
        notiere("4+5 Bibliothek", False, "uebersprungen — gerade laeuft kein Song (kein Track-URI)")

    if rate:
        miss_ratenbudget(token)

    print("\n" + "=" * 50 + "\nZusammenfassung\n" + "=" * 50, flush=True)
    for schritt, ok, detail in ergebnisse:
        print(f"  {'OK  ' if ok else 'FEHL'}  {schritt}: {detail}")
    print()


if __name__ == "__main__":
    main()
