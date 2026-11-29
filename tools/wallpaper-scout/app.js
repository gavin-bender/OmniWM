// Runs from a local file. Ratings and exports never require a network connection.
(() => {
  "use strict";

  const byId = id => document.getElementById(id);
  const catalog = window.SCOUT_CATALOG;
  if (!catalog?.themes?.length || !catalog?.wallpapers?.length || !window.SCOUT_STATE) {
    const status = byId("status");
    status.textContent = "The catalog could not open. Extract the entire Wallpaper Scout folder and open index.html again.";
    status.classList.remove("sr-only");
    status.classList.add("storage-note");
    return;
  }

  const model = window.SCOUT_STATE.create(catalog);
  const themes = new Map(catalog.themes.map(theme => [theme.id, theme]));
  const papers = new Map(catalog.wallpapers.map(paper => [paper.id, paper]));
  const themeButtons = new Map();
  const transfers = new Map();
  const card = byId("card");
  const previewImage = byId("wallpaper-image");
  const darkScheme = window.matchMedia("(prefers-color-scheme: dark)");
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  let view = "discover";
  let preview = "system";
  let displayedId = null;
  let animation = 0;
  let gesture = null;
  let wheelDelta = 0;
  let wheelLocked = false;
  let wheelTimer = 0;
  let preloadImage = null;

  function activeVariant() {
    return preview === "system" ? (darkScheme.matches ? "dark" : "light") : preview;
  }

  function previewPath(paper, variant) {
    return paper[variant === "dark" ? "previewDark" : "previewLight"] || paper[variant];
  }

  function announce(text) {
    byId("status").textContent = text;
  }

  function markButton(button, selected) {
    button.setAttribute(button.getAttribute("role") === "tab" ? "aria-selected" : "aria-pressed", String(selected));
  }

  function makeElement(tag, className, text) {
    const node = document.createElement(tag);
    node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function downloadLink(anchor, paper, variant) {
    const path = paper[variant];
    const script = paper[variant === "dark" ? "downloadDark" : "downloadLight"];
    anchor.download = path.split("/").pop();
    anchor.setAttribute("aria-label", "Download " + paper.name + " in " + variant + " mode");
    if (script) {
      anchor.removeAttribute("href");
      anchor.setAttribute("role", "button");
      anchor.tabIndex = 0;
      anchor.style.cursor = "pointer";
      anchor.dataset.imagePath = path;
      anchor.dataset.imageScript = script;
    } else {
      delete anchor.dataset.imagePath;
      delete anchor.dataset.imageScript;
      anchor.removeAttribute("role");
      anchor.href = path;
      anchor.target = "_blank";
      anchor.rel = "noopener";
    }
  }

  function transferNotice() {
    let notice = byId("transfer-note");
    if (!notice) {
      notice = makeElement("div", "storage-note");
      notice.id = "transfer-note";
      notice.setAttribute("role", "status");
      byId("storage-note").before(notice);
    }
    return notice;
  }

  function discardTransfer(job) {
    if (transfers.get(job.path) !== job) return;
    clearTimeout(job.timer);
    job.script.remove();
    transfers.delete(job.path);
    if (job.url) URL.revokeObjectURL(job.url);
  }

  function transferFailed(job) {
    if (transfers.get(job.path) !== job) return;
    discardTransfer(job);
    const note = transferNotice();
    note.hidden = false;
    let error = byId("transfer-error");
    if (!error) {
      error = document.createElement("span");
      error.id = "transfer-error";
      note.prepend(error);
    }
    error.textContent = "Couldn’t open " + job.name + ". Extract the whole Wallpaper Scout folder and try again. ";
  }

  function saveTransfer(job) {
    transfers.delete(job.path);
    clearTimeout(job.timer);
    const link = document.createElement("a");
    link.href = job.url;
    link.download = job.name;
    if (navigator.userActivation?.isActive === false) {
      // Some browsers require another user gesture if an image takes a long time to prepare.
      const notice = transferNotice();
      notice.hidden = false;
      link.textContent = "Download " + job.name;
      notice.append(link, document.createTextNode(" "));
      link.addEventListener("click", () => {
        setTimeout(() => {
          link.remove();
          if (!notice.childElementCount) notice.hidden = true;
        }, 0);
        setTimeout(() => URL.revokeObjectURL(job.url), 10000);
      }, {once: true});
      return;
    }
    link.hidden = true;
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(job.url), 10000);
    announce("Downloading " + job.name + ".");
  }

  function prepareTransfer(anchor, requested) {
    const path = anchor.dataset.imagePath;
    const oldError = byId("transfer-error");
    if (oldError) {
      const notice = oldError.parentNode;
      oldError.remove();
      if (!notice.childElementCount) notice.hidden = true;
    }
    let job = transfers.get(path);
    if (!job) {
      const script = document.createElement("script");
      job = {path, name: anchor.download, script, requested: false, url: null};
      transfers.set(path, job);
      script.src = anchor.dataset.imageScript;
      script.onerror = () => transferFailed(job);
      script.onload = () => { if (!job.url) transferFailed(job); };
      job.timer = setTimeout(() => transferFailed(job), 30000);
      document.head.append(script);
    }
    if (requested) {
      job.requested = true;
      if (job.url) saveTransfer(job);
      else announce("Preparing " + job.name + ".");
    }
  }

  // Load one local classic script on demand. Unlike fetch(file:), this works when opened from Finder.
  window.SCOUT_IMAGE_DATA = (path, encoded) => {
    const job = transfers.get(path);
    if (!job || job.url) return;
    try {
      let bytes;
      if (typeof Uint8Array.fromBase64 === "function") {
        bytes = Uint8Array.fromBase64(encoded);
      } else {
        const binary = atob(encoded);
        bytes = new Uint8Array(binary.length);
        for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
      }
      const type = /\.png$/i.test(path) ? "image/png" : "image/jpeg";
      job.url = URL.createObjectURL(new Blob([bytes], {type}));
    } catch {
      transferFailed(job);
      return;
    }
    job.script.remove();
    clearTimeout(job.timer);
    // Release speculative pointer-down loads when a drag or cancellation never becomes a click.
    if (job.requested) saveTransfer(job);
    else job.timer = setTimeout(() => discardTransfer(job), 10000);
  };

  document.addEventListener("pointerdown", event => {
    const anchor = event.target.closest?.("[data-image-path]");
    if (anchor && event.isPrimary && event.button === 0) prepareTransfer(anchor, false);
  });
  document.addEventListener("click", event => {
    const anchor = event.target.closest?.("[data-image-path]");
    if (!anchor) return;
    event.preventDefault();
    prepareTransfer(anchor, true);
  });
  document.addEventListener("keydown", event => {
    const anchor = event.target.closest?.("[data-image-path]");
    if (!anchor || (event.key !== "Enter" && event.key !== " ")) return;
    event.preventDefault();
    if (!event.repeat) prepareTransfer(anchor, true);
  });

  function addThemes() {
    const list = byId("theme-list");
    for (const theme of catalog.themes) {
      const button = makeElement("button", "theme-button");
      button.type = "button";
      button.dataset.theme = theme.id;
      const dot = makeElement("span", "theme-dot");
      dot.setAttribute("aria-hidden", "true");
      for (const [i, suffix] of ["", "-2", "-3"].entries()) {
        const color = theme.colors?.[i] || theme.colors?.[0];
        if (color) button.style.setProperty("--theme-color" + suffix, color);
      }
      const label = makeElement("span", "theme-label", theme.name);
      const count = makeElement("span", "theme-progress");
      count.setAttribute("aria-hidden", "true");
      button.append(dot, label, count);
      button.addEventListener("click", () => {
        if (model.themeId === theme.id) return;
        stopGesture();
        model.selectTheme(theme.id);
        render();
        announce(theme.name + " selected.");
      });
      list.append(button);
      themeButtons.set(theme.id, {button, count});
    }
    list.addEventListener("keydown", event => {
      if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
      const step = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
      if (!step) return;
      const current = catalog.themes.findIndex(theme => themeButtons.get(theme.id).button === event.target);
      if (current === -1) return;
      event.preventDefault();
      const next = catalog.themes[(current + step + catalog.themes.length) % catalog.themes.length];
      themeButtons.get(next.id).button.focus();
    });
    byId("theme-count").textContent = String(catalog.themes.length);
  }

  function updateThemes() {
    for (const theme of catalog.themes) {
      const {button, count} = themeButtons.get(theme.id);
      const remaining = model.queue(theme.id).length;
      const saved = model.saved(theme.id).length;
      button.setAttribute("aria-current", String(theme.id === model.themeId));
      button.setAttribute("aria-label", theme.name + ", " + remaining + " remaining, " + saved + " saved");
      count.textContent = String(view === "discover" ? remaining : saved);
    }
    const theme = themes.get(model.themeId);
    byId("theme-name").textContent = theme.name;
    byId("theme-badge").textContent = theme.name;
    const swatches = theme.colors.map(color => {
      const swatch = makeElement("span", "swatch");
      swatch.style.backgroundColor = color;
      return swatch;
    });
    byId("theme-swatches").replaceChildren(...swatches);
  }

  function renderDeck(theme, queue, saved) {
    const paper = papers.get(queue[0]);
    displayedId = paper?.id ?? null;
    byId("deck-content").hidden = !paper;
    byId("empty-deck").hidden = Boolean(paper);
    byId("pass").disabled = !paper;
    byId("like").disabled = !paper;
    byId("undo").disabled = !model.canUndo(theme.id);
    byId("show-saved").hidden = !saved.length;
    byId("revisit").hidden = !theme.picks.some(id => model.decision(theme.id, id) === "pass");
    if (!paper) {
      previewImage.removeAttribute("src");
      preloadImage = null;
      return;
    }
    const variant = activeVariant();
    previewImage.alt = paper.name + ", " + variant + " wallpaper";
    const path = previewPath(paper, variant);
    if (previewImage.getAttribute("src") !== path) {
      previewImage.src = path;
    }
    byId("paper-name").textContent = paper.name;
    byId("paper-artist").textContent = paper.artist || "";
    byId("paper-artist").hidden = !paper.artist;
    byId("position").textContent = (theme.picks.length - queue.length + 1) + " / " + theme.picks.length;
    for (const kind of ["light", "dark"]) {
      downloadLink(byId("download-" + kind), paper, kind);
    }
    const nextPaper = papers.get(queue[1]);
    const nextPath = nextPaper && previewPath(nextPaper, variant);
    if (view === "discover" && nextPath && preloadImage?.getAttribute("src") !== nextPath) {
      preloadImage = new Image();
      preloadImage.src = nextPath;
    }
  }

  function renderSaved(saved) {
    const list = byId("saved-list");
    byId("saved-empty").hidden = saved.length !== 0;
    list.hidden = saved.length === 0;
    const variant = activeVariant();
    const cards = saved.map(id => {
      const paper = papers.get(id);
      const item = makeElement("article", "saved-card");
      const image = makeElement("img", "saved-image");
      image.alt = paper.name + ", " + variant + " wallpaper";
      image.loading = "lazy";
      image.src = previewPath(paper, variant);
      const detail = makeElement("div", "saved-detail");
      detail.append(makeElement("h3", "saved-title", paper.name));
      if (paper.artist) detail.append(makeElement("p", "saved-artist", paper.artist));
      const actions = makeElement("div", "saved-links");
      for (const kind of ["light", "dark"]) {
        const link = makeElement("a", "saved-download", kind === "light" ? "Light" : "Dark");
        downloadLink(link, paper, kind);
        actions.append(link);
      }
      const pass = makeElement("button", "saved-pass", "Pass instead");
      pass.type = "button";
      pass.setAttribute("aria-label", "Pass on " + paper.name);
      pass.addEventListener("click", () => {
        model.vote(model.themeId, id, "pass");
        render();
        const next = list.querySelector("button") || byId("discover-tab");
        next.focus({preventScroll: true});
        announce("Moved " + paper.name + " to passed.");
      });
      actions.append(pass);
      detail.append(actions);
      item.append(image, detail);
      return item;
    });
    list.replaceChildren(...cards);
  }

  function render() {
    clearTimeout(animation);
    animation = 0;
    clearCard();
    const theme = themes.get(model.themeId);
    const queue = model.queue(theme.id);
    const saved = model.saved(theme.id);
    const discovering = view === "discover";
    markButton(byId("discover-tab"), discovering);
    markButton(byId("saved-tab"), !discovering);
    byId("discover-view").hidden = !discovering;
    byId("saved-view").hidden = discovering;
    byId("saved-count").textContent = String(saved.length);
    for (const button of byId("preview-toggle").querySelectorAll("[data-preview]")) {
      markButton(button, button.dataset.preview === preview);
    }
    const note = byId("storage-note");
    note.hidden = model.persistent;
    note.textContent = model.persistent ? "" : "Your browser can keep picks only for this session. Export your picks before closing this page.";
    updateThemes();
    renderDeck(theme, queue, saved);
    if (!discovering) renderSaved(saved);
  }

  function setView(next) {
    stopGesture();
    view = next;
    render();
  }

  function clearCard() {
    delete card.dataset.motion;
    delete card.dataset.intent;
    for (const prop of ["--drag-x", "--drag-angle", "--drag-opacity"]) card.style.removeProperty(prop);
  }

  function resetWheel() {
    clearTimeout(wheelTimer);
    wheelDelta = 0;
    wheelLocked = false;
  }

  function stopGesture() {
    resetWheel();
    const pointer = gesture?.id;
    gesture = null;
    if (pointer != null && card.hasPointerCapture(pointer)) card.releasePointerCapture(pointer);
    clearCard();
  }

  function dragCard(delta, width) {
    card.dataset.motion = "drag";
    card.style.setProperty("--drag-x", delta + "px");
    card.style.setProperty("--drag-angle", Math.max(-9, Math.min(9, delta / width * 20)) + "deg");
    if (Math.abs(delta) < 20) {
      delete card.dataset.intent;
    } else {
      card.dataset.intent = delta > 0 ? "like" : "pass";
      byId("swipe-feedback").textContent = delta > 0 ? "Like" : "Pass";
    }
  }

  function returnCard() {
    if (animation) return;
    card.dataset.motion = "return";
    delete card.dataset.intent;
    card.style.setProperty("--drag-x", "0px");
    card.style.setProperty("--drag-angle", "0deg");
  }

  function rate(choice) {
    if (view !== "discover" || !displayedId || animation) return;
    const id = displayedId;
    const themeId = model.themeId;
    const direction = choice === "like" ? 1 : -1;
    model.vote(themeId, id, choice);
    byId("undo").disabled = !model.canUndo(themeId);
    announce((choice === "like" ? "Saved " : "Passed on ") + papers.get(id).name + " for " + themes.get(themeId).name + ".");
    const finish = () => {
      const focusWasOnVote = [byId("like"), byId("pass")].includes(document.activeElement);
      render();
      if (!displayedId && focusWasOnVote) byId("undo").focus({preventScroll: true});
    };
    if (reduceMotion.matches) {
      finish();
      return;
    }
    card.dataset.motion = "exit";
    card.dataset.intent = choice;
    byId("swipe-feedback").textContent = choice === "like" ? "Like" : "Pass";
    card.style.setProperty("--drag-x", direction * Math.min(260, card.clientWidth * 0.48) + "px");
    card.style.setProperty("--drag-angle", direction * 8 + "deg");
    card.style.setProperty("--drag-opacity", "0");
    animation = setTimeout(finish, 170);
  }

  function undo() {
    if (!model.canUndo(model.themeId)) return;
    stopGesture();
    model.undo(model.themeId);
    render();
    announce("Undid your last change for " + themes.get(model.themeId).name + ".");
  }

  function undoableTarget(target) {
    return target?.isContentEditable || Boolean(target?.closest?.("input, textarea, select"));
  }

  function interactiveTarget(target) {
    return Boolean(target.closest("a, button, input, select, textarea, [contenteditable=true]"));
  }

  // One vote per drag, with native vertical scrolling and pinch zoom preserved.
  card.addEventListener("pointerdown", event => {
    if (view !== "discover" || !displayedId || animation || !event.isPrimary ||
        event.button !== 0 || interactiveTarget(event.target)) return;
    gesture = {id: event.pointerId, x: event.clientX, y: event.clientY, width: card.clientWidth, horizontal: false};
    card.setPointerCapture(event.pointerId);
  });
  card.addEventListener("pointermove", event => {
    if (gesture?.id !== event.pointerId) return;
    const dx = event.clientX - gesture.x;
    const dy = event.clientY - gesture.y;
    if (!gesture.horizontal) {
      if (Math.max(Math.abs(dx), Math.abs(dy)) < 8) return;
      if (Math.abs(dx) <= Math.abs(dy) * 1.15) {
        stopGesture();
        return;
      }
      gesture.horizontal = true;
    }
    event.preventDefault();
    dragCard(dx, gesture.width);
  });
  card.addEventListener("pointerup", event => {
    if (gesture?.id !== event.pointerId) return;
    const {x, horizontal, width} = gesture;
    gesture = null;
    if (card.hasPointerCapture(event.pointerId)) card.releasePointerCapture(event.pointerId);
    const dx = event.clientX - x;
    if (horizontal && Math.abs(dx) >= Math.min(110, Math.max(52, width * 0.15))) {
      rate(dx > 0 ? "like" : "pass");
    } else {
      returnCard();
    }
  });
  function cancelPointer(event) {
    if (gesture?.id !== event.pointerId) return;
    gesture = null;
    returnCard();
  }
  card.addEventListener("lostpointercapture", cancelPointer);
  card.addEventListener("pointercancel", cancelPointer);
  card.addEventListener("dragstart", event => event.preventDefault());

  // Keep the latch through trackpad momentum so one physical swipe never rates two cards.
  byId("deck-content").addEventListener("wheel", event => {
    if (view !== "discover" || !displayedId || event.ctrlKey || gesture || interactiveTarget(event.target)) return;
    if (Math.abs(event.deltaX) < Math.max(1, Math.abs(event.deltaY) * 1.25)) return;
    event.preventDefault();
    clearTimeout(wheelTimer);
    wheelTimer = setTimeout(() => {
      resetWheel();
      returnCard();
    }, 250);
    if (wheelLocked || animation) return;
    const scale = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? card.clientWidth : 1;
    // Wheel deltas describe viewport scrolling; a card follows the finger, in the opposite direction.
    wheelDelta -= event.deltaX * scale;
    const threshold = Math.min(125, Math.max(75, card.clientWidth * 0.12));
    dragCard(wheelDelta * 0.72, card.clientWidth);
    if (Math.abs(wheelDelta) >= threshold) {
      wheelLocked = true;
      rate(wheelDelta > 0 ? "like" : "pass");
    }
  }, {passive: false});

  byId("like").addEventListener("click", () => rate("like"));
  byId("pass").addEventListener("click", () => rate("pass"));
  byId("undo").addEventListener("click", undo);
  byId("discover-tab").addEventListener("click", () => setView("discover"));
  byId("saved-tab").addEventListener("click", () => setView("saved"));
  byId("show-saved").addEventListener("click", () => {
    setView("saved");
    byId("saved-tab").focus({preventScroll: true});
  });
  byId("revisit").addEventListener("click", () => {
    stopGesture();
    model.restorePasses(model.themeId);
    setView("discover");
    byId("pass").focus({preventScroll: true});
    announce("Passed wallpapers are back in the deck.");
  });
  byId("preview-toggle").addEventListener("click", event => {
    const value = event.target.closest("[data-preview]")?.dataset.preview;
    if (!["system", "light", "dark"].includes(value) || value === preview) return;
    stopGesture();
    preview = value;
    render();
    announce("Showing " + activeVariant() + " wallpapers.");
  });
  darkScheme.addEventListener("change", () => {
    if (preview === "system") {
      stopGesture();
      render();
    }
  });
  window.addEventListener("storage", event => {
    if (event.key !== null && event.key !== window.SCOUT_STATE.storageKey) return;
    stopGesture();
    model.refresh();
    render();
  });
  byId("export").addEventListener("click", () => {
    const json = JSON.stringify(model.exportData(), null, 2);
    const url = URL.createObjectURL(new Blob([json], {type: "application/json"}));
    const link = document.createElement("a");
    link.href = url;
    link.download = "wallpaper-scout-picks.json";
    link.hidden = true;
    document.body.append(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 30000);
    announce("Exported your wallpaper picks for all themes.");
  });
  previewImage.addEventListener("error", () => {
    if (displayedId) announce("This preview could not load. Check that the images folder is beside index.html.");
  });
  document.addEventListener("keydown", event => {
    if (event.defaultPrevented || event.isComposing || event.repeat || undoableTarget(event.target)) return;
    if ((event.metaKey || event.ctrlKey) && !event.shiftKey && !event.altKey && event.key.toLowerCase() === "z") {
      if (model.canUndo(model.themeId)) {
        event.preventDefault();
        undo();
      }
      return;
    }
    if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || view !== "discover") return;
    if (event.key === "ArrowLeft" || event.key === "ArrowRight") {
      event.preventDefault();
      rate(event.key === "ArrowRight" ? "like" : "pass");
    }
  });

  addThemes();
  render();
})();
