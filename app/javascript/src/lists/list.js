import { enqueue, pending, onChange, flushSoon } from "./changes_queue";

var heldListItem, heldListItemTimer, clearListItemTimer, clearListActive;

function isUrl(str) {
  return /^https?:\/\/\S+$/.test(str.trim());
}

function markdownLinkPaste(evt) {
  var input = evt.target;
  var pasted = (evt.clipboardData || evt.originalEvent.clipboardData).getData(
    "text",
  );
  if (!pasted) return;

  var start = input.selectionStart;
  var end = input.selectionEnd;
  var selected = input.value.substring(start, end);

  if (!selected || start === end) return;

  var result;
  if (isUrl(pasted.trim()) && !isUrl(selected)) {
    // Highlighted text + pasted URL → [text](url)
    result = "[" + selected + "](" + pasted.trim() + ")";
  } else if (isUrl(selected) && !isUrl(pasted.trim())) {
    // Highlighted URL + pasted text → [text](url)
    result = "[" + pasted.trim() + "](" + selected + ")";
  } else {
    return;
  }

  evt.preventDefault();
  input.value =
    input.value.substring(0, start) + result + input.value.substring(end);
  var cursor = start + result.length;
  input.setSelectionRange(cursor, cursor);
}

function parseParams(str) {
  var pieces = str.split("&"),
    data = {},
    i,
    parts;
  for (i = 0; i < pieces.length; i++) {
    parts = pieces[i].split("=");
    if (parts.length < 2) {
      parts.push("");
    }
    data[decodeURIComponent(parts[0])] = decodeURIComponent(parts[1]);
  }
  return data;
}
params = parseParams(window.location.search.slice(1));

const second = 1000;
const minute = second * 60;
const hour = minute * 60;
const resetModeTimes = {
  kiosk: 30 * minute,
  clear: 3 * second,
};

function parseDuration(str, fallback = 0) {
  if (typeof str !== "string") return fallback;

  const regex = /(\d+)([hms])/g;
  let total = 0;
  let match;

  while ((match = regex.exec(str)) !== null) {
    const value = parseInt(match[1], 10);
    const unit = match[2];

    if (unit === "h") total += value * hour;
    else if (unit === "m") total += value * minute;
    else if (unit === "s") total += value * second;
  }

  return total || fallback;
}

function currentListId() {
  return $(".list-container").attr("data-list-id");
}

function rowFor(ref) {
  var client = /^client:(.+)$/.exec(ref || "");
  if (client) {
    return $(".list-items .list-item-container[data-client-id='" + client[1] + "']");
  }
  return $(".list-items .list-item-container[data-item-id='" + ref + "']");
}

// How a change names its item: the server's id, or, for a row added here that
// the server hasn't numbered yet, the uuid of the add that made it.
function itemRef($container) {
  var id = $container.attr("data-item-id");
  if (id && /^\d+$/.test(id)) return id;
  var clientId = $container.attr("data-client-id");
  return clientId ? "client:" + clientId : null;
}

function placeholderFor(change) {
  var template = document.getElementById("list-item-template");
  if (!template) return null;

  var clone = template.content.firstElementChild.cloneNode(true);
  var $name = $(clone).find(".item-name");
  $name.text(change.name);
  $name.attr("data-raw", change.name).data("raw", change.name);
  clone.classList.add("item-placeholder", "item-queued");
  clone.setAttribute("data-client-id", change.uuid);

  var $section = change.section_id
    ? $(".list-section-tab[data-section-id='" + change.section_id + "'] .section-items")
    : $();
  if ($section.length) {
    $section.prepend(clone);
  } else {
    $(".list-items").prepend(clone);
  }
  return clone;
}

// Lays the changes still waiting to be sent over what's drawn, so a copy from
// before them (a kept copy, or a snapshot that crossed the change in flight)
// never shows a tick undone or an added item missing. Rows a waiting change
// touches are marked until the server has it.
function overlayQueue() {
  var listId = currentListId();
  if (!listId) return;

  $(".list-items .item-pending").removeClass("item-pending");
  var waiting = pending(listId);

  waiting.forEach(function (change) {
    if (change.kind === "add") {
      var $row = $(".list-items .list-item-container[data-client-id='" + change.uuid + "']");
      if ($row.length === 0) $row = $(placeholderFor(change));
      $row.addClass("item-pending");
      return;
    }

    var $item = rowFor(change.item);
    if ($item.length === 0) return;
    $item.addClass("item-pending");

    if (change.kind === "check" || change.kind === "remove") {
      $item.find("input[type=checkbox]").prop("checked", true);
    } else if (change.kind === "uncheck") {
      $item.find("input[type=checkbox]").prop("checked", false);
    } else if (change.kind === "edit" && change.field === "name") {
      $item.find(".item-name").text(change.value).attr("data-raw", change.value).data("raw", change.value);
    } else if (change.kind === "edit" && change.field === "category") {
      $item.find(".list-item-config .category").text(change.value);
    }
  });

  // A queued add the server has answered stays drawn until its row arrives.
  $(".list-items .item-queued").each(function () {
    var clientId = this.getAttribute("data-client-id");
    var stillWaiting = waiting.some(function (change) {
      return change.uuid === clientId;
    });
    if (!stillWaiting) this.classList.remove("item-queued");
  });
}

// An add the server couldn't take (its list is gone, the name was empty) is
// never coming back as a row, so its placeholder goes.
document.addEventListener("lists:changes-answered", function (evt) {
  Object.values(evt.detail || {}).forEach(function (answer) {
    if (answer.status !== "invalid" && answer.status !== "missing") return;
    $(".list-items .item-placeholder[data-client-id='" + answer.uuid + "']").remove();
  });
  overlayQueue();
});

onChange(function () {
  overlayQueue();
});

// Check for data attributes on the list container (allows page-specific overrides)
function getListSettings() {
  const container = document.querySelector(".list-container[data-list-mode]");
  const dataMode = container?.dataset.listMode;
  const dataReset = container?.dataset.listReset;

  const mode =
    params.mode || dataMode || (params.clear == "1" ? "clear" : "normal");
  const reset = parseDuration(params.reset || dataReset, resetModeTimes[mode]);

  return { mode, reset };
}

// ?mode=kiosk | clear | normal
// ?reset=30s | 5m | etc.
// Or use data-list-mode and data-list-reset attributes on .list-container
let listMode, resetTime;
document.addEventListener("DOMContentLoaded", function () {
  const settings = getListSettings();
  listMode = settings.mode;
  resetTime = settings.reset;
});

$(document).on("keyup", "input.filterable", function () {
  var currentText = $(this)
    .val()
    .toLowerCase()
    .replace(/^( *)|( *)$/g, "")
    .replace(/ +/g, " ");

  if (currentText.length == 0) {
    $(".list-item-container").removeClass("hidden");
  } else {
    $(".list-item-container").each(function () {
      var option_with_category =
        $(this).find(".list-item-config .category").text() +
        " " +
        $(this).find(".item-name").text() +
        " " +
        ($(this).attr("data-search-terms") || "");
      var optionText = option_with_category
        .toLowerCase()
        .replace(/^( *)|( *)$/g, "")
        .replace(/ +/g, " ");
      if (optionText.indexOf(currentText) >= 0) {
        $(this).removeClass("hidden");
      } else {
        $(this).addClass("hidden");
      }
    });
  }
});

clearRemovedItems = function () {
  if (resetTime) {
    console.log("Clearing in", resetTime, "ms");
    clearTimeout(clearListItemTimer);
    clearListItemTimer = setTimeout(function () {
      $(".list-item-checkbox:checked").each(function () {
        const wrapper = $(this).closest(".list-item-container");
        if (wrapper.find(".list-item-config .locked").length > 0) {
          $(this).prop("checked", false);
        } else {
          wrapper.remove();
        }
      });
    }, resetTime);
  }
};

window.__listDragging = false;
window.__activeSection = null; // { id, name, color }

function setActiveSection(id, name, color) {
  window.__activeSection = { id: id, name: name, color: color };
  var $indicator = $(".active-section-indicator");
  $indicator.find(".active-section-name").text(name);
  $indicator.css("background-color", color);
  $indicator.removeClass("hidden");
  $(".list-section-tab.section-active").removeClass("section-active");
  $(".list-section-tab[data-section-id='" + id + "']").addClass(
    "section-active",
  );
}

function clearActiveSection() {
  window.__activeSection = null;
  $(".active-section-indicator").addClass("hidden");
  $(".list-section-tab.section-active").removeClass("section-active");
}

let __dragPos = { x: 0, y: 0 };
function __trackPointer(e) {
  let t = e.touches && e.touches[0];
  __dragPos.x = t ? t.pageX : e.pageX;
  __dragPos.y = t ? t.pageY : e.pageY;
}

let __scrollInterval = null;
const SCROLL_SENSITIVITY = 60;
const SCROLL_SPEED = 15;

function __startAutoScroll() {
  __stopAutoScroll();
  __scrollInterval = setInterval(function () {
    let y = __dragPos.y - window.scrollY;
    let vh = window.innerHeight;

    if (y < SCROLL_SENSITIVITY) {
      let intensity = 1 - y / SCROLL_SENSITIVITY;
      window.scrollBy(0, -SCROLL_SPEED * intensity);
    } else if (y > vh - SCROLL_SENSITIVITY) {
      let intensity = 1 - (vh - y) / SCROLL_SENSITIVITY;
      window.scrollBy(0, SCROLL_SPEED * intensity);
    }
  }, 16);
}

function __stopAutoScroll() {
  if (__scrollInterval) {
    clearInterval(__scrollInterval);
    __scrollInterval = null;
  }
}

function __maybeSnapToEdges($item) {
  let $root = $(".list-items");
  if ($root.length == 0) return false;

  let r = $root[0].getBoundingClientRect();
  let y = __dragPos.y - window.scrollY;
  let threshold = 24;

  if (y < r.top + threshold) {
    $item.detach().prependTo($root);
    return true;
  }
  if (y > r.bottom - threshold) {
    $item.detach().appendTo($root);
    return true;
  }
  return false;
}

function __maybeSnapIntoEmptySection($item) {
  let cx = __dragPos.x - window.scrollX;
  let cy = __dragPos.y - window.scrollY;
  let el = document.elementFromPoint(cx, cy);
  let $tab = $(el).closest(".list-section-tab");
  if ($tab.length == 0) return false;

  let $bucket = $tab.children(".section-items").first();
  if ($bucket.children(".list-item-container").length == 0) {
    $item.detach().prependTo($bucket);
    return true;
  }
  return false;
}

function buildFullOrder() {
  let out = [];
  $(".list-items")
    .children(".list-item-container, .list-section-tab")
    .each(function () {
      let $el = $(this);
      if ($el.is(".list-item-container")) {
        out.push({ type: "item", id: $el.data("itemId") });
        return;
      }
      let sid = $el.data("sectionId");
      let items = $el
        .find("> .section-items > .list-item-container")
        .map(function () {
          return { type: "item", id: $(this).data("itemId") };
        })
        .toArray();
      out.push({ type: "section", id: sid, items });
    });
  return out;
}

function debounce(fn, ms) {
  let t;
  return function () {
    clearTimeout(t);
    t = setTimeout(fn, ms);
  };
}
const persistLater = debounce(function () {
  let url = $(".list-items").data("updateUrl");
  if (!url) return;
  $.ajax({
    url,
    type: "POST",
    data: JSON.stringify({ ordered: buildFullOrder() }),
    contentType: "application/json; charset=UTF-8",
    dataType: "json",
  })
    .done(function () {
      reorderWaiting = null;
      window.__listReorderPending = false;
    })
    .fail(function () {
      reorderWaiting = currentListId();
      window.__listReorderPending = true;
    });
}, 60);

// An order dragged with no signal is the order on screen, so it is sent again
// from the screen when the list reconnects, as long as it's still the list
// open. Opening another list first lets it go: the next snapshot redraws the
// server's order.
var reorderWaiting = null;
document.addEventListener("lists:process-queue", function () {
  if (!reorderWaiting || reorderWaiting !== currentListId()) {
    reorderWaiting = null;
    window.__listReorderPending = false;
    return;
  }
  persistLater();
});

function initSortables() {
  $(".list-items, .section-items").each(function () {
    if ($(this).data("ui-sortable")) $(this).sortable("destroy");
  });

  let draggingSection = false;
  const CONNECT_ALL = ".section-items, .list-items";
  const CONNECT_ROOT_ONLY = ".list-items";

  function toggleEmptyHints(on) {
    if (on) {
      $(".section-items").each(function () {
        if ($(this).children(".list-item-container").length == 0) {
          $(this).addClass("__empty-target");
        }
      });
    } else {
      $(".section-items").removeClass("__empty-target");
    }
  }

  function addAnchors() {
    // root edges
    if ($(".list-items > .__root-top-anchor").length == 0) {
      $('<div class="__root-top-anchor" aria-hidden="true">').prependTo(
        ".list-items",
      );
    }
    if ($(".list-items > .__root-bottom-anchor").length == 0) {
      $('<div class="__root-bottom-anchor" aria-hidden="true">').appendTo(
        ".list-items",
      );
    }
    // between sections
    $(".list-section-tab").each(function () {
      if ($(this).next().hasClass("__after-section-anchor")) return;
      $('<div class="__after-section-anchor" aria-hidden="true">').insertAfter(
        $(this),
      );
    });
    // into section (top)
    $(".section-items").each(function () {
      if ($(this).children(".__section-top-anchor").length) return;
      $('<div class="__section-top-anchor" aria-hidden="true">').prependTo(
        $(this),
      );
    });
  }

  function removeAnchors() {
    $(
      ".__root-top-anchor, .__root-bottom-anchor, .__after-section-anchor, .__section-top-anchor",
    ).remove();
  }

  // ROOT: sections + items
  $(".list-items").sortable({
    connectWith: CONNECT_ALL,
    // include anchors as positions (not draggable—no handle inside)
    items:
      "> .list-section-tab, > .list-item-container, > .__root-top-anchor, > .__root-bottom-anchor, > .__after-section-anchor",
    handle: ".list-item-handle",
    cancel: "input,textarea,button,.list-item-field,.list-item-category-field",
    tolerance: "pointer",
    forcePlaceholderSize: true,
    placeholder: "drag-placeholder",

    start: function (e, ui) {
      window.__listDragging = true;
      draggingSection = ui.item.hasClass("list-section-tab");
      $(document).on("mousemove touchmove", __trackPointer);
      __startAutoScroll();
      addAnchors();
      $(".list-section-tab").addClass("__pe-none"); // let hits fall to anchors/buckets
      toggleEmptyHints(true);

      if (draggingSection) {
        $(".list-items").sortable("option", "connectWith", CONNECT_ROOT_ONLY);
        $(".section-items").sortable("option", "disabled", true);
        ui.placeholder
          .addClass("drag-section-placeholder")
          .height(
            ui.item.find(".section-header").outerHeight() ||
              ui.item.outerHeight(),
          );
      } else {
        ui.placeholder.height(ui.item.outerHeight());
      }
    },

    // no detach() calls here -  let Sortable place the placeholder using anchors

    update: function (evt, ui) {
      if (ui.sender) return;
      persistLater();
    },

    stop: function (e, ui) {
      window.__listDragging = false;
      $(document).off("mousemove touchmove", __trackPointer);
      __stopAutoScroll();
      $(".list-section-tab").removeClass("__pe-none");
      toggleEmptyHints(false);
      if (draggingSection) {
        $(".list-items").sortable("option", "connectWith", CONNECT_ALL);
        $(".section-items").sortable("option", "disabled", false);
      }
      draggingSection = false;
      removeAnchors();
      document.dispatchEvent(new Event("lists:persist-order"));
      // A snapshot that arrived mid-drag was held back (list_channel.js).
      document.dispatchEvent(new Event("lists:ws-replay"));
    },
  });

  // SECTION buckets: items only
  $(".section-items").sortable({
    connectWith: CONNECT_ALL,
    items: "> .list-item-container, > .__section-top-anchor", // anchors allowed, sections not
    handle: ".list-item-handle",
    cancel: "input,textarea,button,.list-item-field,.list-item-category-field",
    tolerance: "pointer",
    dropOnEmpty: true,
    forcePlaceholderSize: true,
    placeholder: "drag-placeholder",

    start: function (e, ui) {
      window.__listDragging = true;
      $(document).on("mousemove touchmove", __trackPointer);
      __startAutoScroll();
      addAnchors();
      $(".list-section-tab").addClass("__pe-none");
      toggleEmptyHints(true);
      ui.placeholder.height(ui.item.outerHeight());
    },

    receive: function (e, ui) {
      // backstop: if a section somehow arrives, bounce it
      if (ui.item.hasClass("list-section-tab")) {
        $(this).sortable("cancel");
        return;
      }
      persistLater();
    },

    update: function (evt, ui) {
      if (!ui.sender) persistLater();
    },

    stop: function (e, ui) {
      window.__listDragging = false;
      $(document).off("mousemove touchmove", __trackPointer);
      __stopAutoScroll();
      $(".list-section-tab").removeClass("__pe-none");
      toggleEmptyHints(false);
      removeAnchors();
      document.dispatchEvent(new Event("lists:persist-order"));
      document.dispatchEvent(new Event("lists:ws-replay"));
    },
  });
}

$(document).ready(function () {
  if ($(".ctr-lists, .ctr-list_items").length == 0) {
    return;
  }

  setImportantItems = function () {
    $(".important-list-items").html("");
    $(".list-item-config .important")
      .closest(".list-item-container")
      .each(function () {
        return $(".important-list-items").append($(this).clone());
      });
  };

  // Active section: tap section header to select
  $(document).on("click", ".section-header", function (e) {
    if (window.__listDragging) return;
    if ($(e.target).closest(".list-item-handle, .settings-btn").length) return;

    var $tab = $(this).closest(".list-section-tab");
    var sectionId = $tab.data("sectionId");

    if (window.__activeSection && window.__activeSection.id === sectionId) {
      clearActiveSection();
    } else {
      var name = $tab.find(".section-name").text();
      var color = $tab.css("background-color");
      setActiveSection(sectionId, name, color);
    }
  });

  // Active section: dismiss pill
  $(document).on("click", ".active-section-indicator", function () {
    clearActiveSection();
  });

  // Delegated, because switching lists in place swaps the form for another.
  $(document).on("submit", ".new-list-item-form", function (e) {
    e.preventDefault();
    let input = $(".new-list-item").val();

    if (input == "") {
      $(".new-list-item").val("");
      return false;
    }
    if (input == ".clear") {
      $(".new-list-item").val("");
      clearListActive = true;
      return false;
    }
    if (input == ".reload") {
      $(".new-list-item").val("");
      return window.location.reload(true);
    }
    $(window).animate({ scrollTop: window.scrollHeight }, 300);

    // Saved before it's drawn: the placeholder comes from the queue, so it's
    // already safe by the time it shows.
    var activeSection = window.__activeSection;
    enqueue({
      list_id: currentListId(),
      kind: "add",
      name: input,
      section_id: activeSection ? activeSection.id : null,
    });

    $(".new-list-item").val("");
    return false;
  });

  $(document)
    .on("change", ".list-item-container .list-item-checkbox", function (evt) {
      var $itemField = $(this)
        .closest(".list-item-container")
        .find(".list-item-field");
      if (!$itemField.hasClass("hidden")) {
        $(this).prop("checked", false);
        evt.preventDefault();
        return false;
      }
      var $row = $(this).closest(".list-item-container");
      var ref = itemRef($row);
      if (!ref) return;

      var item_id = $row.attr("data-item-id");
      if (item_id && /^\d+$/.test(item_id)) {
        $(
          ".list-item-container[data-item-id='" +
            item_id +
            "'] input[type=checkbox]",
        ).prop("checked", this.checked);
      }
      enqueue({
        list_id: currentListId(),
        kind: this.checked ? "check" : "uncheck",
        item: ref,
      });
      clearRemovedItems();
    })
    .on("change", ".list-item-options .list-item-checkbox", function (evt) {
      var args = {};
      args.id = $(this).parents(".list-item-options").attr("data-item-id");
      args[$(this).attr("name")] = this.checked;

      $.ajax({
        url: $(this).attr("data-submit-url"),
        type: "PATCH",
        data: args,
      });
    });

  $(document)
    .on("paste", ".list-item-field, .new-list-item", function (evt) {
      markdownLinkPaste(evt.originalEvent || evt);
    })
    .on("keyup", ".list-item-field, .list-item-category-field", function (evt) {
      if (evt.which == keyEvent("ENTER")) {
        $(this).blur();
      }
    })
    .on("click", ".category-btn", function (evt) {
      var evtContainer = $(evt.target).closest(".list-item-container");
      if (evtContainer) {
        evt.stopPropagation();
        if (evtContainer.hasClass("ui-sortable-helper")) {
          return;
        }
        var $itemName = evtContainer.find(".item-name");
        var $itemCategory = evtContainer.find(".list-item-config .category");
        var $itemField = evtContainer.find(".list-item-category-field");
        $itemName.addClass("hidden");
        $itemField.val($itemCategory.text());
        $itemField.removeClass("hidden");
        setTimeout(function () {
          $itemField.focus();
        }, 0);
      }
    })
    .on("blur", ".list-item-field, .list-item-category-field", function () {
      var $container = $(this).closest(".list-item-container"),
        updatedName = $(this).val(),
        $itemName = $container.find(".item-name"),
        $itemField = $(this),
        fieldName = $(this).attr("name");

      $itemName.removeClass("hidden");
      $itemField.addClass("hidden");

      var previous = (
        fieldName === "name"
          ? $itemName.data("raw")
          : $container.find(".list-item-config .category").text()
      );
      if (String(previous || "") === String(updatedName)) return;

      var ref = itemRef($container);
      if (!ref) return;

      enqueue({
        list_id: currentListId(),
        kind: "edit",
        item: ref,
        field: fieldName,
        value: updatedName,
      });
    });

  $(document)
    .on(
      "mousedown touchstart",
      ".list-item-container[data-editable]",
      function (evt) {
        var evtContainer = $(evt.target).closest(".list-item-container");
        const isHandle = $(evt.target).closest(".list-item-handle").length > 0;
        if (!isHandle && evtContainer) {
          // A touch fires mousedown too, so a timer from the first press
          // would otherwise outlive the release.
          clearTimeout(heldListItemTimer);
          heldListItem = evtContainer;
          heldListItemTimer = setTimeout(function () {
            if (!heldListItem || evtContainer.hasClass("ui-sortable-helper")) {
              return;
            }
            var $itemName = heldListItem.find(".item-name");
            var $itemField = heldListItem.find(".list-item-field");
            $itemName.addClass("hidden");
            $itemField.val($itemName.data().raw);
            $itemField.removeClass("hidden");
            $itemField.focus();
          }, 700);
        }
      },
    )
    .on("mousemove scroll", function (evt) {
      if (!heldListItem) {
        return;
      }
      if (
        heldListItem.attr("data-item-id") !=
        $(evt.target).closest(".list-item-container").attr("data-item-id")
      ) {
        heldListItem = null;
        clearTimeout(heldListItemTimer);
      }
    })
    .on("mouseup touchend", function (evt) {
      $(".list-item-field:not(.hidden)").focus();
      heldListItem = null;
      clearTimeout(heldListItemTimer);
    });

  document.addEventListener("lists:rebind", function () {
    initSortables();
  });

  $(document).on("click", ".list-sort-btn", function (evt) {
    evt.preventDefault();
    showModal("#sort-list");
    return false;
  });

  $(document).on("click", "[data-list-sort]", function (evt) {
    evt.preventDefault();
    var listId = currentListId();
    if (!listId) return false;

    var query = { sort: this.getAttribute("data-list-sort") };
    var order = this.getAttribute("data-list-order");
    if (order) query.order = order;
    $.ajax({ url: "/lists/" + listId + "?" + $.param(query), type: "PATCH" });
    hideModal("#sort-list");
    return false;
  });
});

document.addEventListener("lists:process-queue", function () {
  flushSoon();
});

// What a lists page needs each time one is drawn, whether by the server or in
// place from the device's copy (shell.js).
function mountList() {
  clearActiveSection();
  const settings = getListSettings();
  listMode = settings.mode;
  resetTime = settings.reset;
  initSortables();
  overlayQueue();
  if (typeof setImportantItems === "function") setImportantItems();
}

function mountIndex() {
  $(".lists").sortable({
    handle: ".list-item-handle",
    start: function () {
      $(".list-item-container .list-item-field:not(.hidden)").blur();
    },
    update: function (evt, ui) {
      var list_order = $(this)
        .children()
        .map(function () {
          return $(this).attr("data-list-id");
        });
      var url = $(this).attr("data-reorder-url");
      var args = { list_ids: list_order.toArray() };
      $.post(url, args);
    },
  });
}

window.ListsPage = { mountList, mountIndex, overlayQueue };
