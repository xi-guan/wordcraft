set shell := ["bash", "-euo", "pipefail", "-c"]

export CRAFT_I18N_DIR := parent_directory(justfile_directory()) / "craft-i18n"
app := "/Applications/WordCraft.app"
cli := home_directory() / ".local/bin/wordcraft-cli"
versions := home_directory() / ".local/share/wordcraft/versions"
target := env("CARGO_TARGET_DIR", justfile_directory() / "target")
work := target / "macos-package"

_default:
    @just --list --unsorted --list-heading '' --list-prefix='- '

# rebase main onto upstream (or a reviewed commit), then push it to the fork with --force-with-lease
pull rev="upstream/main":
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "$(git branch --show-current)" == main ]] || { echo "✗ switch to main first" >&2; exit 1; }
    echo "→ fetching upstream"
    git fetch upstream
    echo "→ rebasing main onto {{ rev }}"
    git rebase --autostash "{{ rev }}" || { echo "✗ rebase stopped: resolve, git rebase --continue, then git push --force-with-lease origin main" >&2; exit 1; }
    echo "→ pushing main to origin"
    git push --force-with-lease origin main
    echo "✓ pull complete"

# check out craft-i18n at craft-i18n.rev, add the wasm target, fetch crates
setup: _i18n
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ adding wasm32-unknown-unknown target"
    rustup -q target add wasm32-unknown-unknown
    echo "→ fetching crates"
    cargo fetch --locked
    echo "✓ setup complete"

# build WordCraft.app and wordcraft-cli, archive the installed version, then replace it
install: _i18n
    #!/usr/bin/env bash
    set -euo pipefail
    echo "→ building and packaging ({{ arch() }}, release)"
    packaging/macos/package.sh --arch {{ arch() }}
    cli_src=("{{ work }}"/wordcraft-cli-*-macos-{{ arch() }}/wordcraft-cli)
    just _archive
    just _place "{{ work }}/WordCraft.app" "${cli_src[0]}"
    echo "✓ installed $(plutil -extract WordCraftVersion raw -o - "{{ app }}/Contents/Info.plist")"

# delete the build cache, rebuild from scratch and install (asks first)
reinstall:
    #!/usr/bin/env bash
    set -euo pipefail
    if [[ -d "{{ target }}" ]]; then
        du -sh "{{ target }}"
        read -r -p "Delete this build cache and rebuild from scratch? [y/N] " ok
        [[ "$ok" == [yY] ]] || { echo "aborted"; exit 0; }
        echo "→ cargo clean"
        cargo clean
    fi
    just setup
    just install

# pick an archived version with fzf and switch back to it
rollback:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v fzf >/dev/null || { echo "fzf required: brew install fzf" >&2; exit 1; }
    list=$(ls -1t "{{ versions }}" 2>/dev/null || true)
    [[ -n "$list" ]] || { echo "No archived versions in {{ versions }}."; exit 0; }
    pick=$(fzf --header="version to restore (newest archive first)" <<<"$list") || exit 0
    just _archive
    just _place "{{ versions }}/$pick/WordCraft.app" "{{ versions }}/$pick/wordcraft-cli"
    echo "✓ rolled back to $pick"

# remove the installed app and CLI, archived versions and build output (asks first)
uninstall:
    #!/usr/bin/env bash
    set -euo pipefail
    if pgrep -x WordCraft >/dev/null; then echo "✗ quit WordCraft first" >&2; exit 1; fi
    paths=()
    for p in "{{ app }}" "{{ cli }}" "{{ versions }}" "{{ target }}" "{{ justfile_directory() }}/dist"; do
        if [[ -e "$p" ]]; then paths+=("$p"); fi
    done
    [[ ${#paths[@]} -gt 0 ]] || { echo "Nothing to remove."; exit 0; }
    du -sh "${paths[@]}"
    read -r -p "Remove all of these? [y/N] " ok
    [[ "$ok" == [yY] ]] || { echo "aborted"; exit 0; }
    rm -rf "${paths[@]}"
    echo "✓ uninstalled"

# run from source; default opens the sample document with the control channel on 7981
run *args="--sample --control 7981": _i18n
    cargo run --release -p wordcraft -- {{ args }}

# full local CI: fmt, clippy, tests, layer and wasm checks
check: _i18n
    cargo xtask ci

[private]
_i18n:
    #!/usr/bin/env bash
    set -euo pipefail
    rev=$(< craft-i18n.rev)
    if [[ ! -d "$CRAFT_I18N_DIR/.git" ]]; then
        echo "→ cloning craft-i18n into $CRAFT_I18N_DIR"
        git clone https://github.com/storytold/craft-i18n "$CRAFT_I18N_DIR"
    fi
    if [[ "$(git -C "$CRAFT_I18N_DIR" rev-parse HEAD)" != "$rev" ]]; then
        git -C "$CRAFT_I18N_DIR" cat-file -e "$rev^{commit}" 2>/dev/null || git -C "$CRAFT_I18N_DIR" fetch --quiet origin
        echo "→ checking out craft-i18n ${rev:0:7}"
        git -C "$CRAFT_I18N_DIR" checkout --quiet --detach "$rev"
    fi

[private]
_archive:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ -d "{{ app }}" ]] || exit 0
    plist="{{ app }}/Contents/Info.plist"
    ver=$(plutil -extract WordCraftVersion raw -o - "$plist")
    sha=$(plutil -extract WordCraftBuildCommit raw -o - "$plist")
    dest="{{ versions }}/$ver-${sha:0:7}"
    [[ ! -d "$dest" ]] || exit 0
    echo "→ archiving installed $ver-${sha:0:7}"
    mkdir -p "$dest"
    ditto "{{ app }}" "$dest/WordCraft.app"
    if [[ -f "{{ cli }}" ]]; then cp -p "{{ cli }}" "$dest/wordcraft-cli"; fi

[private]
_place app_src cli_src:
    #!/usr/bin/env bash
    set -euo pipefail
    running=0
    if pgrep -x WordCraft >/dev/null; then
        read -r -p "WordCraft is running; quit it now (unsaved changes are lost)? [y/N] " ok
        [[ "$ok" == [yY] ]] || { echo "✗ aborted, nothing replaced" >&2; exit 1; }
        running=1
        echo "→ quitting WordCraft"
        pkill -x WordCraft
        for _ in {1..50}; do pgrep -x WordCraft >/dev/null || break; sleep 0.1; done
        if pgrep -x WordCraft >/dev/null; then echo "✗ WordCraft did not quit" >&2; exit 1; fi
    fi
    echo "→ replacing {{ app }}"
    rm -rf "{{ app }}"
    ditto "{{ app_src }}" "{{ app }}"
    if [[ -f "{{ cli_src }}" ]]; then
        echo "→ replacing {{ cli }}"
        mkdir -p "$(dirname "{{ cli }}")"
        rm -f "{{ cli }}"
        cp -p "{{ cli_src }}" "{{ cli }}"
    fi
    if (( running )); then echo "→ restarting WordCraft"; open "{{ app }}"; fi
