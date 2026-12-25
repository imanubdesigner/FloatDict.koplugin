-- Luacheck configuration for FloatDict.koplugin.
-- Uses a ratchet strategy: strict rules stay enabled globally, with scoped
-- exceptions for pre-existing warnings so new code stays clean.

std = "luajit"

read_globals = {
    "G_reader_settings",
    "G_defaults",
}

exclude_files = {
    "tests/**",
    "tools/**",
}

-- Global ignores for codebase-wide conventions:
--   212: unused argument (callbacks and KOReader widget methods)
--   213: unused loop variable
--   631: line too long (>120 chars)
ignore = { "212", "213", "631" }

-- Scoped exception for intentional empty skip branch in modules/preview.lua.
files["modules/preview.lua"] = { ignore = { "542" } }
