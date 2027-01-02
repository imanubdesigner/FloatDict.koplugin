#!/usr/bin/env bash
# Runs the FloatDict test suite.
#   ./run.sh                 uses `luajit` from PATH
#   LUA=luajit ./run.sh      the interpreter KOReader actually ships
#
# The FastDict modules use LuaJIT's ffi and bit libraries, so plain
# Lua 5.x cannot run these tests.
set -euo pipefail
cd "$(dirname "$0")"

LUA="${LUA:-luajit}"

PLUGIN="${FLOATDICT_PLUGIN_DIR:-$(cd .. && pwd)}"
export FLOATDICT_PLUGIN_DIR="$PLUGIN"

if [ ! -f "$PLUGIN/main.lua" ]; then
    echo "plugin not found: $PLUGIN" >&2
    exit 1
fi

for name in dictzip stardict engine utf8 wordreview presets pinned_dictionaries bilingual_dictionaries edit_word custom_icons nearby_results dict_compat_and_nav kindle_customization popup_layout popup_font_size dict_css_scaling fastdict_fix_html morph_stemmer minimal_mode default_icons external_plugins highlight_styles button_bar_editor step2_pickers step3_appearance dispatcher updater xray_bridge floating_translate floating_wikipedia wiki_fullpage copy_selected_text user_reports_650 l10n; do
    echo "=== test_${name}"
    "$LUA" "test_${name}.lua"
done

if command -v luac5.1 >/dev/null 2>&1; then
    echo "=== syntax check (luac5.1)"
    for f in "$PLUGIN"/*.lua "$PLUGIN"/modules/*.lua; do
        [ -f "$f" ] && luac5.1 -p "$f"
    done
    echo "OK"
fi

if command -v luacheck >/dev/null 2>&1 && [ -f "$PLUGIN/.luacheckrc" ]; then
    echo "=== lint (luacheck)"
    (cd "$PLUGIN" && luacheck -q .)
fi

echo "ALL GREEN"
