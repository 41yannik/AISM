#!/bin/bash
# Creates a self-signed code-signing identity so the Accessibility grant
# survives rebuilds.
#
# macOS binds a TCC grant to the bundle's designated requirement. An ad-hoc
# signature has no stable identity, so its requirement is the concrete
# CDHash and every rebuild produces a new one: the switch in System Settings
# still looks on while AXIsProcessTrusted() correctly returns false. With a
# certificate the requirement becomes "identifier … and certificate leaf =
# H"…"", which is the same for every build signed by this certificate.
#
# Local development only. A self-signed bundle cannot be notarized and must
# never be distributed; the release path stays Developer ID.
set -euo pipefail

IDENTITY_NAME="AISM Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$IDENTITY_NAME\""; then
    echo "Identität \"$IDENTITY_NAME\" existiert bereits:"
    security find-identity -v -p codesigning | grep -F "\"$IDENTITY_NAME\""
    echo
    echo "Nichts zu tun. Bauen mit: ./scripts/package-app.sh"
    exit 0
fi

# All key material lives in a temp dir and is removed on exit: a .p12 in the
# repository is a hard governance failure, and a private key has no business
# outliving this script.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
chmod 700 "$WORK"

echo "==> Zertifikat erzeugen"
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -subj "/CN=$IDENTITY_NAME" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

PASSWORD="$(openssl rand -base64 24)"
openssl pkcs12 -export -legacy \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$IDENTITY_NAME" -out "$WORK/identity.p12" \
    -passout "pass:$PASSWORD" 2>/dev/null \
    || openssl pkcs12 -export \
        -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
        -name "$IDENTITY_NAME" -out "$WORK/identity.p12" \
        -passin "pass:" -passout "pass:$PASSWORD"

echo "==> In den Anmeldeschlüsselbund importieren"
# -T grants codesign access to the key without a dialog per build.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -f pkcs12 \
    -P "$PASSWORD" -T /usr/bin/codesign

echo "==> Als vertrauenswürdig für Codesignierung eintragen"
echo "    (macOS fragt gleich nach dem Anmeldepasswort)"
# User domain, not admin: this trust is for this account only.
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

echo "==> Schlüsselzugriff für codesign freischalten"
# Without this codesign hits errSecInternalComponent on the first build.
security set-key-partition-list -S apple-tool:,apple:,codesign: \
    -s -k "" "$KEYCHAIN" >/dev/null 2>&1 \
    || echo "    Hinweis: Falls beim Bauen ein Dialog erscheint, \"Immer erlauben\" wählen."

if ! security find-identity -v -p codesigning | grep -qF "\"$IDENTITY_NAME\""; then
    echo >&2
    echo "FEHLER: \"$IDENTITY_NAME\" wird nicht als gültige Identität geführt." >&2
    echo "Häufigste Ursache: Der Vertrauensdialog wurde abgelehnt." >&2
    echo "Prüfen mit: security find-identity -v -p codesigning" >&2
    exit 1
fi

echo
echo "OK: $(security find-identity -v -p codesigning | grep -F "\"$IDENTITY_NAME\"")"
echo
echo "Nächste Schritte:"
echo "  1. ./scripts/package-app.sh              (nutzt die Identität automatisch)"
echo "  2. tccutil reset Accessibility de.yannik.AISessionMonitor"
echo "  3. App nach /Applications kopieren, starten, Bedienungshilfen einmal erteilen"
echo
echo "Die Freigabe überlebt ab jetzt jeden Neubau, solange dieses Zertifikat signiert."
