#!/usr/bin/env python3
"""Comprueba, antes de subirla, que la app exportada conserva sus permisos (doc. 08 §6).

Sin HealthKit o sin el App Group, la app se instala pero no lee Salud ni comparte datos con los widgets y el reloj, y no se
nota hasta abrirla. Compara lo que pide cada .entitlements del repositorio con lo que lleva la firma de la app, los widgets,
la app del Watch y sus complicaciones. Los registros son públicos: no imprime identificadores ni nombres.

Uso (en macOS): scripts/check_ipa.py <carpeta de la exportación> <número de build>
"""
import datetime
import glob
import os
import plistlib
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "Recupera.app"
WATCH = f"{APP}/Watch/RecuperaWatch.app"
# Dentro del .ipa, y lo que pide cada uno.
BUNDLES = {
    APP: "App/Recupera.entitlements",
    f"{APP}/PlugIns/RecuperaWidgets.appex": "Widgets/RecuperaWidgets.entitlements",
    WATCH: "Watch/RecuperaWatch.entitlements",
    f"{WATCH}/PlugIns/RecuperaWatchWidgets.appex": "WatchWidgets/RecuperaWatchWidgets.entitlements",
}


def requested(path, bundle_id):
    """Los permisos del repositorio, con el identificador puesto; los vacíos (una lista sin nada) no piden nada."""
    with open(os.path.join(ROOT, path), "rb") as f:
        raw = f.read().replace(b"$(APP_BUNDLE_ID)", bundle_id.encode())
    return {k: v for k, v in plistlib.loads(raw).items() if v not in (False, [], "")}


def signed(bundle):
    """Los permisos que lleva la firma."""
    out = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", bundle], capture_output=True, check=True).stdout
    return plistlib.loads(out) if out.strip() else {}


def problems(entitlements, wanted, info, build, is_app):
    out = []
    for key, value in wanted.items():
        have = entitlements.get(key)
        missing = [v for v in value if v not in (have or [])] if isinstance(value, list) else have != value
        if missing:
            out.append(f"falta el permiso {key}")
    ident = info.get("CFBundleIdentifier", "")
    if not str(entitlements.get("application-identifier", "")).endswith("." + ident):
        out.append("la firma no es de un perfil de esta app (application-identifier)")
    if entitlements.get("get-task-allow"):
        out.append("lleva la firma de desarrollo (get-task-allow)")
    if is_app and not entitlements.get("beta-reports-active"):
        out.append("no vale para TestFlight (beta-reports-active)")
    if is_app:
        # Sin el día de la compilación, la app no podría avisar de que TestFlight deja de abrirla a los 90.
        try:
            age = (datetime.datetime.now(datetime.timezone.utc).date() - datetime.date.fromisoformat(info.get("RecuperaBuiltOn", ""))).days
        except ValueError:
            age = None
        if age not in (0, 1):
            out.append("no lleva el día en que se compiló (RecuperaBuiltOn)")
    if info.get("CFBundleVersion") != build:
        out.append(f"la build es la {info.get('CFBundleVersion')} y tenía que ser la {build}")
    return out


def main(folder, build):
    app_id = os.environ["APP_BUNDLE_ID"].strip()
    packages = glob.glob(os.path.join(folder, "*.ipa"))
    if len(packages) != 1:
        sys.exit(f"❌ En la exportación hay {len(packages)} archivos .ipa y tenía que haber uno.")
    failed = False
    with tempfile.TemporaryDirectory() as tmp:
        with zipfile.ZipFile(packages[0]) as z:
            z.extractall(tmp)
        payload = os.path.join(tmp, "Payload")
        found = {os.path.relpath(p, payload) for ext in ("app", "appex") for p in glob.glob(f"{payload}/**/*.{ext}", recursive=True)}
        for extra in sorted(found - set(BUNDLES)):
            failed = True
            print(f"❌ {extra}: no está en la lista de scripts/check_ipa.py")
        for bundle, file in BUNDLES.items():
            path = os.path.join(payload, bundle)
            if bundle not in found:
                failed = True
                print(f"❌ {bundle}: no está en la app")
                continue
            with open(os.path.join(path, "Info.plist"), "rb") as f:
                info = plistlib.load(f)
            wanted = requested(file, app_id)
            errors = problems(signed(path), wanted, info, build, bundle == APP)
            failed = failed or bool(errors)
            print(f"❌ {bundle}: {'; '.join(errors)}" if errors else f"✅ {bundle}: build {build}, {', '.join(wanted)}")
    summary = os.path.join(folder, "DistributionSummary.plist")
    if os.path.exists(summary):
        with open(summary, "rb") as f:
            items = [i for group in plistlib.load(f).values() for i in group]
        print("Certificado:", ", ".join(sorted({(i.get("certificate") or {}).get("type", "?") for i in items})))
    if failed:
        sys.exit("La app exportada no está bien: no se sube.")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
