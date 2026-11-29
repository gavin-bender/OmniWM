(() => {
  "use strict";

  const storageKey = "wallpaper-scout.decisions.v1";

  function create(catalog, storage) {
    const themes = new Map(catalog.themes.map(theme => [theme.id, theme]));
    const wallpapers = new Map(catalog.wallpapers.map(wallpaper => [wallpaper.id, wallpaper]));
    const decks = new Map(catalog.themes.map(theme => [
      theme.id, [...new Set(theme.picks)].filter(id => wallpapers.has(id))
    ]));
    const firstTheme = themes.has(catalog.defaultTheme) ? catalog.defaultTheme : catalog.themes[0].id;
    let selected = firstTheme;
    let history = new Map();
    let decisions = new Map();
    let previousRaw;

    function applyEvent(votes, event) {
      if (event.type === "restorePasses") {
        for (const [id, vote] of votes) {
          if (vote === "pass") votes.delete(id);
        }
      } else {
        votes.set(event.id, event.type);
      }
    }

    function replay(events) {
      const votes = new Map();
      for (const event of events) applyEvent(votes, event);
      return votes;
    }

    function refresh() {
      if (!storage) return;
      let raw;
      try {
        raw = storage.getItem(storageKey);
      } catch {
        storage = null;
        return;
      }
      if (raw === previousRaw) return;
      let saved;
      try {
        saved = raw ? JSON.parse(raw) : {};
      } catch {
        return;
      }
      if (!saved || (raw && saved.version !== 1)) return;
      history = new Map();
      decisions = new Map();
      for (const [themeId, deck] of decks) {
        const records = saved.history?.[themeId];
        if (!Array.isArray(records)) continue;
        const events = records.filter(event => event && (event.type === "restorePasses" ||
          (["like", "pass"].includes(event.type) && deck.includes(event.id))));
        history.set(themeId, events);
        decisions.set(themeId, replay(events));
      }
      selected = themes.has(saved.theme) ? saved.theme : firstTheme;
      previousRaw = raw;
    }

    function persist() {
      if (!storage) return;
      const raw = JSON.stringify({version: 1, theme: selected, history: Object.fromEntries(history)});
      try {
        storage.setItem(storageKey, raw);
        previousRaw = raw;
      } catch {
        storage = null;
      }
    }

    function decision(themeId, id) {
      return decisions.get(themeId)?.get(id) ?? null;
    }

    function append(themeId, event) {
      const events = history.get(themeId) ?? [];
      const votes = decisions.get(themeId) ?? new Map();
      events.push(event);
      history.set(themeId, events);
      applyEvent(votes, event);
      decisions.set(themeId, votes);
      persist();
      return true;
    }

    try {
      if (storage === undefined) storage = window.localStorage;
      if (storage) {
        const probe = storageKey + ".probe";
        storage.setItem(probe, "1");
        storage.removeItem(probe);
      }
    } catch {
      storage = null;
    }
    refresh();

    function byVote(themeId, vote) {
      return (decks.get(themeId) ?? []).filter(id => decision(themeId, id) === vote);
    }

    function describe(id) {
      const { name, artist, light, dark, source, license } = wallpapers.get(id);
      return { id, name, artist, light: light.split("/").pop(), dark: dark.split("/").pop(), source, license };
    }

    return {
      get themeId() { return selected; },
      get persistent() { return Boolean(storage); },
      refresh,
      selectTheme(themeId) {
        refresh();
        if (!themes.has(themeId)) return false;
        selected = themeId;
        persist();
        return true;
      },
      decision,
      queue: themeId => byVote(themeId, null),
      saved: themeId => byVote(themeId, "like"),
      vote(themeId, id, type) {
        refresh();
        if (!["like", "pass"].includes(type) || !decks.get(themeId)?.includes(id)) return false;
        if (decision(themeId, id) === type) return false;
        return append(themeId, { type, id });
      },
      canUndo: themeId => Boolean(history.get(themeId)?.length),
      undo(themeId) {
        refresh();
        const events = history.get(themeId);
        if (!events?.length) return false;
        events.pop();
        decisions.set(themeId, replay(events));
        persist();
        return true;
      },
      restorePasses(themeId) {
        refresh();
        if (!byVote(themeId, "pass").length) return false;
        return append(themeId, { type: "restorePasses" });
      },
      exportData() {
        refresh();
        return {
          format: "Wallpaper Scout",
          version: 1,
          exportedAt: new Date().toISOString(),
          themes: catalog.themes.map(({ id, name }) => ({
            id, name,
            liked: byVote(id, "like").map(describe),
            passed: byVote(id, "pass").map(describe)
          }))
        };
      }
    };
  }

  window.SCOUT_STATE = { create, storageKey };
})();
