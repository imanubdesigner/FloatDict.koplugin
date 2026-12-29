/* FloatDict website. Author: Manuel B. */
(() => {
  const toggle = document.querySelector("[data-theme-toggle]");
  const meta = document.querySelector('meta[name="color-scheme"]');

  if (!toggle || !meta) return;

  const current = () => (meta.getAttribute("content") === "dark" ? "dark" : "light");

  const applyTheme = (theme) => {
    meta.setAttribute("content", theme);
    document.documentElement.dataset.theme = theme;
    const label = theme === "dark" ? "Switch to light theme" : "Switch to dark theme";
    toggle.setAttribute("aria-label", label);
    toggle.setAttribute("title", label);
  };

  applyTheme(current());

  toggle.addEventListener("click", () => {
    const next = current() === "dark" ? "light" : "dark";
    try {
      localStorage.setItem("floatdict-theme", next);
      localStorage.setItem("starlight-theme", next);
    } catch {}
    applyTheme(next);
  });

  window.addEventListener("storage", (event) => {
    if (event.key === "floatdict-theme" || event.key === "starlight-theme") {
      applyTheme(event.newValue === "dark" ? "dark" : "light");
    }
  });
})();

(() => {
  const heroCard = document.querySelector("[data-fd-card]");
  const controls = document.querySelector("[data-fd-controls]");
  const readerCard = document.querySelector("[data-reader-card]");
  if (!heroCard || !controls) return;

  const entries = [
    {
      dict: "English Lexicon",
      pron: "/ˈmɛm.ə.ri/",
      pos: "noun",
      def: "Something kept in mind and passed on with care; what remains of someone's work after a page is turned.",
      example: "“Every reader who opens the book keeps that memory close.”",
    },
    {
      dict: "Reader's Wordbook",
      pron: "/ˈmɛm.ə.ri/",
      pos: "noun",
      def: "A quiet trace left by someone who built a helpful tool and invited others to carry it forward.",
      example: "“A margin note can hold a memory for years.”",
    },
    {
      dict: "Concise Etymology",
      pron: "/ˈmɛm.ə.ri/",
      pos: "origin",
      def: "From Latin memoria, mindful: to remember is to keep looking after what mattered.",
      example: "“In printed books, the word often sits near the dedication leaf.”",
    },
  ];

  const actionNotes = {
    highlight: "Highlight applies your selected underline or pattern style.",
    search_book: "Fulltext search finds every other occurrence in the book.",
    wikipedia: "Floating Wikipedia shows clean article intros with optional S/M/L lead images and a Full button.",
    vocabulary: "Save for review adds the word to this book's Word Review list.",
    translate: "Floating Translate runs Google Translate, DeepL, or Gemini with automatic fallback.",
  };

  let entryIndex = 0;

  const wordEl = heroCard.querySelector("[data-fd-word]");
  const pronEl = heroCard.querySelector("[data-fd-pron]");
  const counterEl = heroCard.querySelector("[data-fd-counter]");
  const metaTopEl = heroCard.querySelector("[data-fd-meta]");
  const metaBottomEl = heroCard.querySelector("[data-fd-meta-bottom]");
  const defEl = heroCard.querySelector("[data-fd-def]");
  const exampleEl = heroCard.querySelector("[data-fd-example]");
  const statusEl = controls.querySelector("[data-fd-status]");

  const styleButtons = [...controls.querySelectorAll("[data-set-style]")];
  const barButtons = [...controls.querySelectorAll("[data-set-bar]")];
  const iconSetButtons = [...controls.querySelectorAll("[data-set-icon-set]")];
  const minimalButton = controls.querySelector("[data-toggle-minimal]");

  const setStatus = (text) => {
    if (statusEl) statusEl.textContent = text;
  };

  const syncCardsAttr = (key, value) => {
    heroCard.dataset[key] = value;
    if (readerCard && key !== "minimal") {
      readerCard.dataset[key] = value;
    }
  };

  const renderEntry = () => {
    const entry = entries[entryIndex];
    if (wordEl) wordEl.textContent = "memory";
    if (pronEl) pronEl.textContent = entry.pron;
    if (counterEl) counterEl.textContent = `${entryIndex + 1}/${entries.length}`;
    if (metaTopEl) metaTopEl.textContent = entry.dict;
    if (metaBottomEl) metaBottomEl.textContent = entry.dict;
    if (defEl) {
      defEl.textContent = "";
      const pos = document.createElement("em");
      pos.textContent = entry.pos;
      defEl.append(pos, ` ${entry.def}`);
    }
    if (exampleEl) exampleEl.textContent = entry.example;
  };

  const syncDisabledStates = () => {
    const minimal = heroCard.dataset.minimal === "true";
    const textOnly = heroCard.dataset.bar === "text";
    for (const button of barButtons) {
      button.disabled = minimal;
    }
    for (const button of iconSetButtons) {
      button.disabled = minimal || textOnly;
    }
  };

  const cycleEntry = (step) => {
    entryIndex = (entryIndex + step + entries.length) % entries.length;
    renderEntry();
    setStatus(`Dictionary ${entryIndex + 1} of ${entries.length}: ${entries[entryIndex].dict}.`);
  };

  for (const button of styleButtons) {
    button.addEventListener("click", () => {
      syncCardsAttr("style", button.dataset.setStyle);
      for (const item of styleButtons) {
        item.setAttribute("aria-pressed", String(item === button));
      }
      setStatus(`Popup style: ${button.textContent.trim()}.`);
    });
  }

  for (const button of barButtons) {
    button.addEventListener("click", () => {
      syncCardsAttr("bar", button.dataset.setBar);
      for (const item of barButtons) {
        item.setAttribute("aria-pressed", String(item === button));
      }
      syncDisabledStates();
      setStatus(`Button display: ${button.textContent.trim()}.`);
    });
  }

  for (const button of iconSetButtons) {
    button.addEventListener("click", () => {
      syncCardsAttr("iconSet", button.dataset.setIconSet);
      for (const item of iconSetButtons) {
        item.setAttribute("aria-pressed", String(item === button));
      }
      setStatus(`Icon set: ${button.textContent.trim()}.`);
    });
  }

  if (minimalButton) {
    minimalButton.addEventListener("click", () => {
      const next = heroCard.dataset.minimal !== "true";
      heroCard.dataset.minimal = String(next);
      minimalButton.setAttribute("aria-pressed", String(next));
      syncDisabledStates();
      setStatus(
        next
          ? "Minimal mode on. Word and definition only; swipe to switch dictionary on e-ink."
          : "Minimal mode off. Toolbar and dictionary source restored."
      );
    });
  }

  heroCard.addEventListener("click", (event) => {
    const target = event.target.closest("button");
    if (!target) return;
    if (target.dataset.fdNav === "prev") {
      cycleEntry(-1);
    } else if (target.dataset.fdNav === "next" || target.hasAttribute("data-fd-counter")) {
      cycleEntry(1);
    } else if (target.dataset.cardAction && actionNotes[target.dataset.cardAction]) {
      setStatus(actionNotes[target.dataset.cardAction]);
    }
  });

  syncDisabledStates();
})();

(() => {
  const card = document.querySelector("[data-reader-card]");
  const sheet = document.querySelector("[data-reader-sheet]");
  const backdrop = document.querySelector("[data-reader-backdrop]");
  const closeBtn = document.querySelector("[data-reader-close]");
  const wordRefs = [...document.querySelectorAll("[data-lookup]")];
  if (!card || !wordRefs.length) return;

  const base = document.querySelector('link[rel="canonical"]')?.getAttribute("href") || "";
  const docsBase = base.includes("/FloatDict.koplugin/")
    ? "/FloatDict.koplugin/docs/"
    : "/docs/";

  const featureEntries = {
    styles: {
      word: "four styles",
      group: "Appearance",
      meta: "Appearance > Customize appearance",
      def: "Classic uses a rounded floating card with a full-width footer. Kobo uses sharp corners and compact buttons. Kobo Compact places buttons beside the headword. Kindle docks to the screen edge with top tabs and pagination arrows. Preview all four live in the fixed-height Customize appearance editor.",
      example: "Switch styles, height, font size, and borders without leaving the editor.",
      href: `${docsBase}features/`,
    },
    position: {
      word: "near the word",
      group: "Appearance",
      meta: "Appearance > Popup position",
      def: "Choose from five modes: Near word (with an 8 dp safety gap above or below the selection), Screen edge, Pin to top, Pin to center (always), or Pin to bottom. Card height scales from 20% to 100% with optional Fixed card height and a customizable Close button icon at 85% or taller.",
      example: "Kindle disables Near word and keeps Screen edge, Top, Center (dual rules), and Bottom.",
      href: `${docsBase}settings/`,
    },
    translate: {
      word: "Floating Translate",
      group: "Translate",
      meta: "Translate > Floating Translate",
      def: "Translates single words and multi-line selections in the floating card using Google Translate (default), DeepL, or Gemini (gemini-3.5-flash-lite). Gemini falls back to DeepL (if configured), then Google Translate; DeepL falls back to Google Translate. Switch Target language directly in the menu and use Copy or Details on the bar.",
      example: "Turn off Floating Translate anytime to return to KOReader's native translator dialog.",
      href: `${docsBase}features/#floating-translate`,
    },
    wikipedia: {
      word: "Floating Wikipedia",
      group: "Wikipedia",
      meta: "Wikipedia > Floating Wikipedia",
      def: "Displays Wikipedia article intros in all four shared popup styles with optional Small, Medium, or Large adaptive lead images, 1/N result navigation, and a quick Dict / Translate / Wikipedia bridge. Tap Full to open KOReader's complete native article.",
      example: "Turn off Floating Wikipedia anytime to use KOReader's default Wikipedia window.",
      href: `${docsBase}features/#floating-wikipedia`,
    },
    minimal: {
      word: "Minimal mode",
      group: "Appearance",
      meta: "Appearance > Minimal mode",
      def: "Strips buttons, tabs, dictionary name, counter, and close button from any popup style, leaving only the headword and its definition.",
      example: "Swipe left or right to switch dictionaries; tap outside the card to close.",
      href: `${docsBase}features/`,
    },
    cascade: {
      word: "cascade",
      group: "Navigation",
      meta: "Definition links",
      def: "Tap a word inside any definition (including Word Review) to push a new card onto the trail, up to four cards deep. Try clicking ",
      example: "Select a word in the breadcrumb above to step back.",
      href: `${docsBase}features/`,
      links: [
        { word: "care", target: "cascade_care" },
        { word: "keep", target: "cascade_keep" },
      ],
      trail: ["memory"],
    },
    cascade_care: {
      word: "care",
      group: "Cascade",
      meta: "English Lexicon",
      def: "Serious attention and thought applied to doing something well or keeping someone supported. Next step: ",
      example: "Tap any earlier entry in the breadcrumb to return.",
      href: `${docsBase}features/`,
      links: [{ word: "keep", target: "cascade_keep" }],
      trail: ["memory", "care"],
    },
    cascade_keep: {
      word: "keep",
      group: "Cascade",
      meta: "English Lexicon",
      def: "To continue holding, maintaining, or passing along something worth preserving. Return to ",
      example: "Breadcrumb depth caps at four cards so chains stay manageable.",
      href: `${docsBase}features/`,
      links: [{ word: "memory", target: "cascade" }],
      trail: ["memory", "care", "keep"],
    },
    picker: {
      word: "dictionary picker",
      group: "Navigation",
      meta: "Result counter (1/3)",
      def: "Tap the result counter or dictionary name to jump straight to any matching dictionary. Hold the previous or next arrow to skip to the first or last result.",
      example: "Follows KOReader presets and profiles by default, with custom ordering available.",
      href: `${docsBase}features/`,
    },
    pageturn: {
      word: "page-turn buttons",
      group: "Navigation",
      meta: "Hardware keys",
      def: "Use physical or Bluetooth page-turn keys to scroll long definitions. At the end or start of an entry, the same press moves into the next or previous dictionary.",
      example: "Keeps reading one-handed on button-equipped e-readers.",
      href: `${docsBase}features/`,
    },
    fastdict: {
      word: "FastDict",
      group: "Dictionary",
      meta: "Dictionary > Fast lookups (FastDict)",
      def: "Pure LuaJIT and FFI StarDict engine that answers exact lookups in-process by binary searching .idx and .syn files and inflating only needed .dict.dz chunks.",
      example: "Toggle it off anytime to compare with KOReader's built-in sdcv lookup.",
      href: `${docsBase}fastdict/`,
    },
    nearby: {
      word: "nearby words",
      group: "Dictionary",
      meta: "Buttons & Icons > Previous / Next word",
      def: "Optional hidden buttons that step to adjacent headwords inside the active dictionary via FastDict while keeping other active dictionaries intact.",
      example: "Enable Previous word and Next word under Dictionary bar buttons.",
      href: `${docsBase}fastdict/`,
    },
    fallback: {
      word: "sdcv",
      group: "Dictionary",
      meta: "Automatic fallback",
      def: "Fuzzy searches, special query syntax, unsupported formats, and cold indexes over 4 MiB defer to sdcv so lookups never freeze the screen.",
      example: "Sidecar .fdx caches for large dictionaries build in a low-priority subprocess.",
      href: `${docsBase}fastdict/`,
    },
    xray: {
      word: "X-Ray entries",
      group: "Dictionary",
      meta: "Dictionary > X-Ray integration",
      def: "When xray.koplugin is active, matching characters, historical figures, locations, and terms appear in a single spoiler-safe X-Ray card alongside your dictionaries, even without a dictionary hit.",
      example: "Place X-Ray before or after dictionaries, or open its native detail view directly.",
      href: `${docsBase}features/#x-ray-integration`,
    },
    mixed: {
      word: "Mixed",
      group: "Buttons & Icons",
      meta: "Buttons & Icons > Dictionary bar buttons",
      def: "One 3-tab editor covers Dictionary, Translate, and Wikipedia with Inherit from Dictionary ON by default. Pick Icons, Text, or Mixed mode above a live SVG preview strip, toggle Shown directly per row, keep ext:* plugin buttons grouped, and tap any center row for the mini-inspector.",
      example: "Inactive rows dim their icon, label, and chevron together on e-ink.",
      href: `${docsBase}settings/`,
    },
    icons: {
      word: "58 built-in icons",
      group: "Buttons & Icons",
      meta: "Buttons & Icons > Icon set",
      def: "Two monochrome 40x40 SVG families: Editorial Line and Bold Duotone (29 icons each, including Full, Copy, Details, Close, Settings, Got It, and Forgot), plus external or hidden folder browsing with multi-token search and page jump.",
      example: "Toggle Editorial Line and Bold Duotone in the hero controls to switch these samples.",
      href: `${docsBase}features/#buttons--icons`,
      showIcons: true,
    },
    smallmenu: {
      word: "small menu",
      group: "Selection",
      meta: "Selection & Small menu",
      def: "Compact text-only bar with up to five actions (including Add Note, Close popup, and third-party plugin buttons). Smart Highlight turns 2+ word selections into instant highlights.",
      example: "Requires Enable Floating Dictionary ON, card height under 60%, and hides when a card covers 80% or more of the screen.",
      href: `${docsBase}settings/`,
    },
    highlights: {
      word: "15 highlight patterns",
      group: "Highlights",
      meta: "Highlight styles",
      def: "Visual 3-column grid extending KOReader's native highlight styles with seven underlines, six patterns and fills, and two solid fills. Draft thickness (1-20 px) and darkness (0-100%) update the live lexicon sample before you tap Use style.",
      example: "Cancel discards draft changes. Set default via long-press or the Set default button.",
      href: `${docsBase}features/`,
      showHighlights: true,
    },
    wordreview: {
      word: "Word Review",
      group: "Word Review",
      meta: "Book sidecar (.sdr)",
      def: "Saves words to wordreview_history.lua inside each book's .sdr folder. Review popups match your active style (full-bleed docked in Kindle, centered card otherwise) with a header close button. Optional Auto-save captures looked-up words.",
      example: "Mastered words are skipped in review cards and stay listed under Mastered.",
      href: `${docsBase}word-review/`,
    },
    flashcards: {
      word: "Got It and Forgot",
      group: "Word Review",
      meta: "Word Review > Manage saved words",
      def: "Review saved words with their context sentence, tap See Definition, swipe between dictionaries, and mark known words as mastered.",
      example: "Built-in Got It and Forgot SVG icons match both Editorial Line and Bold Duotone.",
      href: `${docsBase}word-review/`,
    },
    vocab: {
      word: "Vocabulary Builder",
      group: "Word Review",
      meta: "Word Review > Save destination",
      def: "When KOReader's Vocabulary Builder is active, choose Word Review only, Vocabulary Builder only, or Both (default). Auto-save never duplicates into Vocabulary Builder.",
      example: "Dimmed in the menu when Vocabulary Builder is not enabled.",
      href: `${docsBase}word-review/`,
    },
    languages: {
      word: "five languages",
      group: "Appearance",
      meta: "Appearance > Language",
      def: "Ships with self-contained gettext catalogs for English, Spanish, Italian, Portuguese, and Brazilian Portuguese, selectable independently of KOReader.",
      example: "Menu labels update live when you switch language.",
      href: `${docsBase}features/`,
    },
  };

  const wordEl = card.querySelector("[data-reader-word]");
  const counterEl = card.querySelector("[data-reader-counter]");
  const metaEl = card.querySelector("[data-reader-meta]");
  const defEl = card.querySelector("[data-reader-def]");
  const exampleEl = card.querySelector("[data-reader-example]");
  const breadcrumbEl = card.querySelector("[data-reader-breadcrumb]");
  const iconsEl = card.querySelector("[data-reader-icons]");
  const highlightsEl = card.querySelector("[data-reader-highlights]");
  const linkEl = card.querySelector("[data-reader-link]");

  const isMobile = () => window.matchMedia("(max-width: 60rem)").matches;

  const setSheetOpen = (open) => {
    if (!sheet || !backdrop) return;
    sheet.classList.toggle("is-open", open);
    backdrop.hidden = !open;
    if (open && closeBtn) closeBtn.focus();
  };

  const renderBreadcrumb = (trail) => {
    if (!breadcrumbEl) return;
    if (!trail || !trail.length) {
      breadcrumbEl.hidden = true;
      breadcrumbEl.textContent = "";
      return;
    }
    breadcrumbEl.hidden = false;
    breadcrumbEl.textContent = "";
    trail.forEach((step, idx) => {
      if (idx > 0) {
        const sep = document.createElement("span");
        sep.textContent = " \u2192 ";
        sep.setAttribute("aria-hidden", "true");
        breadcrumbEl.append(sep);
      }
      if (idx === trail.length - 1) {
        const current = document.createElement("strong");
        current.textContent = step;
        breadcrumbEl.append(current);
      } else {
        const btn = document.createElement("button");
        btn.type = "button";
        btn.textContent = step;
        btn.className = "fd-crumb-btn";
        const targetKey = step === "memory" ? "cascade" : `cascade_${step}`;
        btn.addEventListener("click", () => renderFeature(targetKey, false));
        breadcrumbEl.append(btn);
      }
    });
  };

  const renderFeature = (key, fromWordRef) => {
    const entry = featureEntries[key];
    if (!entry) return;

    if (fromWordRef) {
      for (const ref of wordRefs) {
        ref.setAttribute("aria-pressed", String(ref.dataset.lookup === key));
      }
    }

    if (wordEl) wordEl.textContent = entry.word;
    if (counterEl) counterEl.textContent = entry.group;
    if (metaEl) metaEl.textContent = entry.meta;
    if (exampleEl) exampleEl.textContent = entry.example;
    if (linkEl) linkEl.setAttribute("href", entry.href);
    if (iconsEl) iconsEl.hidden = !entry.showIcons;
    if (highlightsEl) highlightsEl.hidden = !entry.showHighlights;

    renderBreadcrumb(entry.trail);

    if (defEl) {
      defEl.textContent = "";
      defEl.append(entry.def);
      if (entry.links) {
        entry.links.forEach((item, idx) => {
          if (idx > 0) defEl.append(" or ");
          const linkBtn = document.createElement("button");
          linkBtn.type = "button";
          linkBtn.className = "fd-inline-link";
          linkBtn.textContent = item.word;
          linkBtn.addEventListener("click", () => renderFeature(item.target, false));
          defEl.append(linkBtn);
        });
        defEl.append(".");
      }
    }

    if (fromWordRef && isMobile()) {
      setSheetOpen(true);
    }
  };

  for (const ref of wordRefs) {
    ref.addEventListener("click", () => {
      renderFeature(ref.dataset.lookup, true);
    });
  }

  if (closeBtn) {
    closeBtn.addEventListener("click", () => setSheetOpen(false));
  }
  if (backdrop) {
    backdrop.addEventListener("click", () => setSheetOpen(false));
  }
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && sheet?.classList.contains("is-open")) {
      setSheetOpen(false);
    }
  });
})();

(() => {
  const scroller = document.querySelector("[data-ereader-scroll]");
  const pageEl = document.querySelector("[data-ereader-page]");
  const pctEl = document.querySelector("[data-ereader-pct]");
  if (!scroller || !pageEl || !pctEl) return;

  const update = () => {
    const maxScroll = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    if (maxScroll <= 1) {
      pageEl.textContent = "1 / 1";
      pctEl.textContent = "100%";
      return;
    }
    const pages = Math.max(2, Math.ceil(scroller.scrollHeight / scroller.clientHeight));
    const ratio = Math.min(1, Math.max(0, scroller.scrollTop / maxScroll));
    const current = Math.min(pages, Math.floor(ratio * (pages - 0.001)) + 1);
    const pct = Math.min(100, Math.round(((scroller.scrollTop + scroller.clientHeight) / scroller.scrollHeight) * 100));
    pageEl.textContent = `${current} / ${pages}`;
    pctEl.textContent = `${pct}%`;
  };

  scroller.addEventListener("scroll", update, { passive: true });
  window.addEventListener("resize", update);
  update();
})();
