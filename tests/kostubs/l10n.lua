-- stub of the plugin's l10n module for tests that only need _() to be an
-- identity function. test_l10n.lua loads the real l10n.lua with dofile.
return { gettext = function(s) return s end }
