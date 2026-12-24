#!/usr/bin/env bash
# Exporta el archivo de Xcode firmado para App Store Connect (doc. 08 §6): a una carpeta, para comprobarlo, o directo a
# TestFlight. La firma de distribución y los perfiles los pone Apple con la clave de la API; aquí no se crea ningún certificado.
# Uso: scripts/testflight_export.sh export|upload <Recupera.xcarchive> <carpeta>
set -euo pipefail
DESTINATION="$1"
ARCHIVE="$2"
OUT="$3"
KEY="$HOME/private_keys/AuthKey_${ASC_KEY_ID}.p8"

# Con la firma ad hoc, el archivo puede no llevar el equipo; la exportación lo busca ahí.
PLIST="$ARCHIVE/Info.plist"
/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:Team" "$PLIST" > /dev/null 2>&1 \
  || /usr/libexec/PlistBuddy -c "Add :ApplicationProperties:Team string $APPLE_TEAM_ID" "$PLIST"

OPTIONS="$(mktemp -d)/ExportOptions.plist"
cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>${DESTINATION}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>${APPLE_TEAM_ID}</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

# Los registros son públicos: en un error, Xcode puede escribir el nombre del equipo, que es el tuyo. Sin búfer (-u), para que si la
# subida se atasca se vea por dónde iba.
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE" -exportOptionsPlist "$OPTIONS" -exportPath "$OUT" \
  -allowProvisioningUpdates \
  -authenticationKeyPath "$KEY" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID" 2>&1 \
  | sed -u -E -e 's/([Tt]eam) "[^"]*"/\1 «…»/g' -e 's/([Tt]eam) “[^”]*”/\1 «…»/g'
