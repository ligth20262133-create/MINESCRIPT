
#!/bin/bash
set -Eeuo pipefail

REPO="ligth20262133-create/Horizon-Offline-Launcher"
TAG="backup-linux-2026-12-01"
ASSET="horizon-offline-launcher"
VERSION="26.3"

echo "=========================================="
echo "             MINESCRIPT"
echo "       HORIZON + MINECRAFT 26.3"
echo "=========================================="
echo

read -rp "Nome da pasta de instalação: " NAME
if [[ ! "$NAME" =~ ^[a-zA-Z0-9._-]+$ ]]; then
    echo "Nome inválido."
    exit 1
fi

BASE="$HOME/Jogos-Horizon/$NAME"
HORIZON="$BASE/Horizon"
MC="$BASE/Minecraft"
VERSION_DIR="$MC/versions/$VERSION"
JAR="$VERSION_DIR/$VERSION.jar"
BIN="$HORIZON/$ASSET"

if [[ -e "$BASE" ]]; then
    echo "Pasta existente: $BASE"
    read -rp "Continuar e aproveitar os arquivos existentes? [s/N] " ANSWER
    [[ "$ANSWER" =~ ^[sS]$ ]] || exit 1
fi

mkdir -p "$HORIZON" "$VERSION_DIR" "$MC/libraries" "$MC/assets"

echo
echo "[1/6] Instalando dependências..."

PACKAGES=(curl ca-certificates python3 libxkbcommon-x11-0
libwayland-client0 libx11-xcb1 libfontconfig1 libvulkan1
libxcb-cursor0 libasound2t64)

if [[ $EUID -eq 0 ]]; then
    apt-get install -y "${PACKAGES[@]}"
elif command -v sudo >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y "${PACKAGES[@]}"
else
    echo "É necessário sudo para instalar dependências."
    exit 1
fi

echo
echo "[2/6] Baixando Horizon do GitHub..."

if [[ ! -s "$BIN" ]]; then
    curl -fL --retry 3 --progress-bar \
      "https://github.com/$REPO/releases/download/$TAG/$ASSET" \
      -o "$BIN"
fi
chmod +x "$BIN"

echo
echo "[3/6] Baixando Minecraft 26.3 e recursos..."

python3 - "$VERSION" "$MC" <<'PY'
import concurrent.futures
import hashlib
import json
import pathlib
import platform
import sys
import urllib.request

version, root_arg = sys.argv[1:3]
root = pathlib.Path(root_arg).resolve()
version_dir = root / "versions" / version
libraries_dir = root / "libraries"
assets_dir = root / "assets"

def fetch(url):
    req = urllib.request.Request(url, headers={"User-Agent": "MINESCRIPT/1.0"})
    with urllib.request.urlopen(req, timeout=90) as response:
        return response.read()

def save(url, path, sha1=None, size=None):
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)

    if path.exists():
        data = path.read_bytes()
        if ((not sha1 or hashlib.sha1(data).hexdigest() == sha1)
                and (size is None or len(data) == size)):
            return

    data = fetch(url)
    if sha1 and hashlib.sha1(data).hexdigest() != sha1:
        raise RuntimeError("SHA1 incorreto: " + str(path))
    if size is not None and len(data) != size:
        raise RuntimeError("Tamanho incorreto: " + str(path))
    path.write_bytes(data)

def safe_path(base, relative):
    path = (base / relative).resolve()
    if path != base.resolve() and base.resolve() not in path.parents:
        raise RuntimeError("Caminho inválido no manifesto")
    return path

print("Consultando manifesto Mojang...")
manifest = json.loads(fetch(
    "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
))
entry = next((v for v in manifest["versions"] if v["id"] == version), None)
if not entry:
    raise RuntimeError("Versão não encontrada: " + version)

metadata = json.loads(fetch(entry["url"]))
client = metadata["downloads"]["client"]

save(client["url"], version_dir / (version + ".jar"),
     client.get("sha1"), client.get("size"))

(version_dir / (version + ".json")).write_text(
    json.dumps(metadata, indent=2), encoding="utf-8"
)

arch = platform.machine().lower()
arch = "x86_64" if arch in ("amd64", "x86_64") else arch

def allowed(lib):
    rules = lib.get("rules")
    if not rules:
        return True
    result = False
    for rule in rules:
        os_rule = rule.get("os", {})
        if os_rule.get("name") not in (None, "linux"):
            continue
        rule_arch = os_rule.get("arch")
        if rule_arch and rule_arch != arch:
            continue
        if "features" in rule:
            continue
        result = rule["action"] == "allow"
    return result

tasks = []
for lib in metadata.get("libraries", []):
    if not allowed(lib):
        continue
    downloads = lib.get("downloads", {})
    artifact = downloads.get("artifact")
    if artifact:
        tasks.append((artifact["url"],
                      safe_path(libraries_dir, artifact["path"]),
                      artifact.get("sha1"), artifact.get("size")))

    native_key = lib.get("natives", {}).get("linux")
    if native_key:
        native_key = native_key.replace("${arch}", "64")
        native = downloads.get("classifiers", {}).get(native_key)
        if native:
            tasks.append((native["url"],
                          safe_path(libraries_dir, native["path"]),
                          native.get("sha1"), native.get("size")))

print("Bibliotecas:", len(tasks))
def do_task(task):
    save(*task)

with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    for i, _ in enumerate(pool.map(do_task, tasks), 1):
        if i % 25 == 0 or i == len(tasks):
            print(f"Bibliotecas: {i}/{len(tasks)}")

asset_index = metadata.get("assetIndex")
if asset_index:
    index_path = assets_dir / "indexes" / (asset_index["id"] + ".json")
    save(asset_index["url"], index_path,
         asset_index.get("sha1"), asset_index.get("size"))
    index = json.loads(index_path.read_text(encoding="utf-8"))
    objects = index.get("objects", {})
    print("Recursos:", len(objects))

    def download_object(item):
        _, obj = item
        digest = obj["hash"]
        relative = digest[:2] + "/" + digest
        destination = assets_dir / "objects" / relative
        url = "https://resources.download.minecraft.net/" + relative
        save(url, destination, digest, obj.get("size"))

    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        for i, _ in enumerate(pool.map(download_object, objects.items()), 1):
            if i % 100 == 0 or i == len(objects):
                print(f"Recursos: {i}/{len(objects)}")

print("Minecraft 26.3 baixado.")
PY

echo
echo "[4/6] Criando inicializador isolado..."

mkdir -p "$BASE/bin" "$BASE/config" "$BASE/data" "$BASE/cache"

cat > "$BASE/bin/iniciar-horizon" <<EOF
#!/bin/bash
BASE="$BASE"
export XDG_CONFIG_HOME="\$BASE/config"
export XDG_DATA_HOME="\$BASE/data"
export XDG_CACHE_HOME="\$BASE/cache"
exec "$BIN" "\$@"
EOF

chmod +x "$BASE/bin/iniciar-horizon"

echo
echo "[5/6] Configurando o Horizon desta instalação..."

export XDG_CONFIG_HOME="$BASE/config"
export XDG_DATA_HOME="$BASE/data"
export XDG_CACHE_HOME="$BASE/cache"

test -x "$BIN" || { echo "Horizon não encontrado."; exit 1; }
test -s "$JAR" || { echo "JAR não encontrado."; exit 1; }
test -d "$MC/libraries" || exit 1
test -d "$MC/assets" || exit 1

"$BIN" settings minecraft-dir "$MC"
"$BIN" settings minecraft-jar "$JAR"

echo
echo "Preparando Minecraft 26.3..."
echo "Aguarde a conclusão do Horizon."

"$BIN" prepare --minecraft "$MC"

echo
echo "[6/6] Configurações opcionais..."

read -rp "Criar atalho na área de trabalho? [y/N]: " DESKTOP
if [[ "$DESKTOP" =~ ^[yY]$ ]]; then
    if command -v xdg-user-dir >/dev/null 2>&1; then
        DESKTOP_DIR="$(xdg-user-dir DESKTOP)"
    else
        DESKTOP_DIR="$HOME/Desktop"
    fi
    mkdir -p "$DESKTOP_DIR"
    cat > "$DESKTOP_DIR/Horizon-$NAME.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Horizon - $NAME
Comment=Horizon Offline Launcher
Exec=$BASE/bin/iniciar-horizon
Terminal=false
Categories=Game;
EOF
    chmod +x "$DESKTOP_DIR/Horizon-$NAME.desktop"
fi

read -rp "Criar comando horizon no terminal? [y/N]: " MAKE_ALIAS
if [[ "$MAKE_ALIAS" =~ ^[yY]$ ]]; then
    touch "$HOME/.bashrc"
    grep -v '^alias horizon=' "$HOME/.bashrc" > "$HOME/.bashrc.tmp" || true
    mv "$HOME/.bashrc.tmp" "$HOME/.bashrc"
    echo "alias horizon='$BASE/bin/iniciar-horizon'" >> "$HOME/.bashrc"
    echo "Ative com: source ~/.bashrc"
fi

echo
echo "=========================================="
echo "       MINESCRIPT CONCLUÍDO"
echo "=========================================="
echo "Instalação: $BASE"
echo "Horizon: $BIN"
echo "Minecraft: $JAR"
echo

read -rp "Abrir este Horizon agora? [y/N]: " OPEN_NOW
if [[ "$OPEN_NOW" =~ ^[yY]$ ]]; then
    "$BASE/bin/iniciar-horizon" &
fi
