#!/bin/bash
if [ -z "${BASH_VERSION:-}" ]; then
    export MINESCRIPT_BASH_REEXEC=1
    exec bash "$0" "$@"
fi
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
    echo "Nome inválido. Use letras, números, ponto, _ ou -."
    exit 1
fi

BASE="$HOME/Jogos/$NAME"
HORIZON="$BASE/Horizon"
MC="$BASE/Minecraft"
VERSION_DIR="$MC/versions/$VERSION"
LIBRARIES="$MC/libraries"
ASSETS="$MC/assets"

if [[ -e "$BASE" ]]; then
    echo "A pasta já existe: $BASE"
    read -rp "Deseja continuar e aproveitar os arquivos existentes? [s/N] " ANSWER
    [[ "$ANSWER" =~ ^[sS]$ ]] || exit 1
fi

mkdir -p "$HORIZON" "$VERSION_DIR" "$LIBRARIES" "$ASSETS"

echo
echo "[1/5] Instalando dependências do Linux..."

PACKAGES=(
    curl
    ca-certificates
    python3
    libxkbcommon-x11-0
    libwayland-client0
    libx11-xcb1
    libfontconfig1
    libvulkan1
    libxcb-cursor0
    libasound2t64
)

if command -v apt-get >/dev/null 2>&1; then
    if [[ $EUID -eq 0 ]]; then
        apt-get install -y "${PACKAGES[@]}"
    elif command -v sudo >/dev/null 2>&1; then
        sudo apt-get update
        sudo apt-get install -y "${PACKAGES[@]}"
    else
        echo "Não encontrei sudo. Instale as dependências manualmente."
        exit 1
    fi
else
    echo "Gerenciador apt não encontrado. Instale as dependências do sistema."
    exit 1
fi

echo
echo "[2/5] Baixando Horizon do seu GitHub..."

HORIZON_URL="https://github.com/$REPO/releases/download/$TAG/$ASSET"

curl -fL --retry 3 --progress-bar \
    "$HORIZON_URL" \
    -o "$HORIZON/$ASSET"

chmod +x "$HORIZON/$ASSET"

echo "Executável salvo em: $HORIZON/$ASSET"

echo
echo "[3/5] Baixando Minecraft oficial e dependências..."

python3 - "$VERSION" "$MC" <<'PY'
import concurrent.futures
import hashlib
import json
import os
import pathlib
import platform
import urllib.request
import zipfile

version, root_arg = __import__("sys").argv[1:3]
root = pathlib.Path(root_arg).resolve()
version_dir = root / "versions" / version
libraries_dir = root / "libraries"
assets_dir = root / "assets"
natives_dir = root / "natives"

def fetch(url):
    request = urllib.request.Request(
        url, headers={"User-Agent": "MINESCRIPT/1.0"}
    )
    with urllib.request.urlopen(request, timeout=90) as response:
        return response.read()

def save_verified(url, destination, sha1=None, size=None):
    destination = pathlib.Path(destination)
    destination.parent.mkdir(parents=True, exist_ok=True)

    if destination.exists():
        data = destination.read_bytes()
        if ((sha1 is None or hashlib.sha1(data).hexdigest() == sha1)
                and (size is None or len(data) == size)):
            return "já existe"

    data = fetch(url)

    if sha1 and hashlib.sha1(data).hexdigest() != sha1:
        raise RuntimeError("SHA1 incorreto: " + str(destination))
    if size is not None and len(data) != size:
        raise RuntimeError("Tamanho incorreto: " + str(destination))

    destination.write_bytes(data)
    return "baixado"

def safe_path(base, relative):
    path = (base / relative).resolve()
    if path != base.resolve() and base.resolve() not in path.parents:
        raise RuntimeError("Caminho inválido no manifesto")
    return path

print("Consultando manifesto da Mojang...")
manifest = json.loads(fetch(
    "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"
))

entry = next(
    (item for item in manifest["versions"] if item["id"] == version),
    None
)
if entry is None:
    raise RuntimeError("Versão não encontrada: " + version)

metadata = json.loads(fetch(entry["url"]))

client = metadata["downloads"]["client"]
save_verified(
    client["url"],
    version_dir / (version + ".jar"),
    client.get("sha1"),
    client.get("size")
)

(version_dir / (version + ".json")).write_text(
    json.dumps(metadata, indent=2),
    encoding="utf-8"
)

print("JAR e JSON oficiais preparados.")

os_name = "linux"
arch = platform.machine().lower()
arch = "x86_64" if arch in ("x86_64", "amd64") else arch

def allowed(lib):
    rules = lib.get("rules")
    if not rules:
        return True

    result = False
    for rule in rules:
        os_rule = rule.get("os", {})
        if os_rule.get("name") not in (None, os_name):
            continue
        rule_arch = os_rule.get("arch")
        if rule_arch and rule_arch not in (arch, "x86_64"):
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
        tasks.append((
            artifact["url"],
            safe_path(libraries_dir, artifact["path"]),
            artifact.get("sha1"),
            artifact.get("size")
        ))

    natives = lib.get("natives", {})
    native_key = natives.get("linux")
    classifiers = downloads.get("classifiers", {})

    if native_key:
        native_key = native_key.replace("${arch}", "64")
        native = classifiers.get(native_key)
        if native:
            tasks.append((
                native["url"],
                safe_path(libraries_dir, native["path"]),
                native.get("sha1"),
                native.get("size")
            ))

print("Baixando bibliotecas:", len(tasks))

def do_task(task):
    url, path, sha1, size = task
    return save_verified(url, path, sha1, size)

with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    for i, result in enumerate(pool.map(do_task, tasks), 1):
        if i % 25 == 0 or i == len(tasks):
            print(f"Bibliotecas: {i}/{len(tasks)}")

asset_index = metadata.get("assetIndex")
if asset_index:
    index_id = asset_index["id"]
    index_path = assets_dir / "indexes" / (index_id + ".json")

    save_verified(
        asset_index["url"], index_path,
        asset_index.get("sha1"), asset_index.get("size")
    )

    index = json.loads(index_path.read_text(encoding="utf-8"))
    objects = index.get("objects", {})

    print("Baixando recursos:", len(objects))

    def download_object(item):
        name, obj = item
        digest = obj["hash"]
        relative = digest[:2] + "/" + digest
        destination = assets_dir / "objects" / relative
        url = "https://resources.download.minecraft.net/" + relative
        return save_verified(url, destination, digest, obj.get("size"))

    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        for i, result in enumerate(pool.map(download_object, objects.items()), 1):
            if i % 100 == 0 or i == len(objects):
                print(f"Recursos: {i}/{len(objects)}")

    (assets_dir / "indexes").mkdir(parents=True, exist_ok=True)

print("Download do Minecraft concluído.")
print("JAR:", version_dir / (version + ".jar"))
print("Bibliotecas:", libraries_dir)
print("Recursos:", assets_dir)
PY

echo
echo
echo "[4/5] Criando inicializador isolado..."

mkdir -p "$BASE/bin" "$BASE/config" "$BASE/data" "$BASE/cache"

cat > "$BASE/bin/iniciar-horizon" <<HORIZON_EOF
#!/bin/bash
BASE="$BASE"
export XDG_CONFIG_HOME="\$BASE/config"
export XDG_DATA_HOME="\$BASE/data"
export XDG_CACHE_HOME="\$BASE/cache"
exec "$HORIZON/$ASSET" "\$@"
HORIZON_EOF

chmod +x "$BASE/bin/iniciar-horizon"

echo
echo "[5/5] Configurações opcionais"

read -rp "Criar atalho na área de trabalho? [y/N]: " DESKTOP

if [[ "$DESKTOP" =~ ^[yY]$ ]]; then
    if command -v xdg-user-dir >/dev/null 2>&1; then
        DESKTOP_DIR="$(xdg-user-dir DESKTOP)"
    else
        DESKTOP_DIR="$HOME/Desktop"
    fi

    mkdir -p "$DESKTOP_DIR"

    cat > "$DESKTOP_DIR/Horizon-$NAME.desktop" <<DESKTOP_EOF
[Desktop Entry]
Type=Application
Name=Horizon - $NAME
Comment=Horizon Offline Launcher
Exec=$BASE/bin/iniciar-horizon
Terminal=false
Categories=Game;
DESKTOP_EOF

    chmod +x "$DESKTOP_DIR/Horizon-$NAME.desktop"
    echo "Atalho criado em: $DESKTOP_DIR/Horizon-$NAME.desktop"
else
    echo "Atalho não criado."
fi

read -rp "Criar comando horizon no terminal? [y/N]: " MAKE_ALIAS

if [[ "$MAKE_ALIAS" =~ ^[yY]$ ]]; then
    touch "$HOME/.bashrc"
    grep -v '^alias horizon=' "$HOME/.bashrc" > "$HOME/.bashrc.tmp" || true
    mv "$HOME/.bashrc.tmp" "$HOME/.bashrc"
    echo "alias horizon='$BASE/bin/iniciar-horizon'" >> "$HOME/.bashrc"
    echo "Alias criado. Ative com: source ~/.bashrc"
else
    echo "Alias não criado."
fi

echo
echo "=========================================="
echo "         MINESCRIPT CONCLUÍDO"
echo "=========================================="
echo
echo "Pasta principal: $BASE"
echo "Horizon:         $HORIZON/$ASSET"
echo "Minecraft JAR:   $VERSION_DIR/$VERSION.jar"
echo "Minecraft JSON:  $VERSION_DIR/$VERSION.json"
echo "Bibliotecas:     $LIBRARIES"
echo "Recursos:        $ASSETS"
echo "Inicializador:   $BASE/bin/iniciar-horizon"
echo
echo "PRIMEIRA EXECUÇÃO:"
echo "1. Abra o Horizon."
echo "2. Selecione o JAR em Choose jar."
echo "3. Clique em Prepare."
echo "4. Aguarde a preparação terminar."
echo "5. Clique em Play."
echo
read -rp "Deseja abrir o Horizon agora? [y/N]: " OPEN_NOW

if [[ "$OPEN_NOW" =~ ^[yY]$ ]]; then
    "$BASE/bin/iniciar-horizon" &
fi

echo
echo "MINESCRIPT finalizado."
