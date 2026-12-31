// The household's menu (/menu): the dishes, grouped by course and added like
// list items, each opening in place to set how it's cooked and which sides go
// with it; the week's plan, rolled by meal, by day or all at once, with the
// shopping it needs; and the ingredients, each marked always or never on hand
// when the Stock pages don't say. Every change saves as it's made, and every open menu page
// in the household redraws when one changes.
import { Monitor } from "./dashboard/cells/monitor";
import { rollStaysPut } from "./kitchen/logic";

const COURSE_TITLES = { entree: "Entrées", side: "Sides", dessert: "Desserts", drink: "Drinks" };
const COURSE_NAMES = { entree: "Entrée", side: "Side", dessert: "Dessert", drink: "Drink" };
const ADD_PROMPTS = { entree: "Add an entrée", side: "Add a side", dessert: "Add a dessert", drink: "Add a drink" };
const MEAL_NAMES = { breakfast: "Breakfast", lunch: "Lunch", dinner: "Dinner", snack: "Snack" };
const MEAL_ICONS = { breakfast: "🍳", lunch: "🥪", dinner: "🍽️", snack: "🍪" };
const WEEK = 7;
const ASSUMES = [["auto", "Auto"], ["always", "Always"], ["never", "Never"]];

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  Object.entries(attrs).forEach(([key, value]) => {
    if (value == null || value === false) return;
    if (key === "text") node.textContent = value;
    else if (key === "class") node.className = value;
    else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else node.setAttribute(key, value === true ? "" : value);
  });
  (Array.isArray(children) ? children : [children]).forEach((child) => {
    if (child == null || child === false) return;
    node.appendChild(typeof child === "string" ? document.createTextNode(child) : child);
  });
  return node;
}

// The ⓘ beside a label; components/panel_info.js opens and closes it.
function info(label, text) {
  return [
    el("button", {
      type:            "button",
      class:           "panel-info",
      "data-panel-info": true,
      "aria-expanded": "false",
      "aria-label":    `About ${label}`,
      text:            "i",
    }),
    el("span", { class: "panel-info-tip", role: "tooltip", hidden: true, text }),
  ];
}

function csrfToken() {
  return document.querySelector("meta[name='csrf-token']")?.content || "";
}

async function request(url, method = "GET", body = null) {
  const res = await fetch(url, {
    method,
    credentials: "same-origin",
    headers:     { "Accept": "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrfToken() },
    body:        body ? JSON.stringify(body) : undefined,
  });
  if (res.status === 204) return null;
  const reply = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(reply.error || "Not saved");
  return reply;
}

function failed(error) {
  const message = error?.message || String(error);
  if (typeof addFlashAlert === "function") addFlashAlert(message);
  else console.warn(message);
}

function addDays(iso, days) {
  const date = new Date(`${iso}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

function boot() {
  const page = document.querySelector("[data-menu]");
  const seed = document.getElementById("menu-bootstrap");
  if (!page || !seed) return;

  const urls = page.dataset;
  const energyEl = page.querySelector("[data-menu-energy]");
  const dishesEl = page.querySelector("[data-menu-dishes]");
  const weekEl = page.querySelector("[data-menu-week]");
  const ingredientsEl = page.querySelector("[data-menu-ingredients]");

  let board = JSON.parse(seed.textContent);
  let view = "dishes";
  let weekStart = board.days?.[0]?.date || board.today;
  let openId = null;
  let groupFor = null;
  let pickerKey = null;
  let links = null;
  let shopping = null;
  let ingredients = null;
  let ingredientOpen = null;
  let stale = false;

  // [level, label] for each energy level, lowest first.
  const levels = () => board.energies.map((choice) => [choice.level, choice.label]);
  const dishById = (id) => board.dishes.find((dish) => dish.id === Number(id));
  const dishName = (id) => dishById(id)?.name || "";
  const byCourse = (course) => board.dishes.filter((dish) => dish.course === course);

  // ---- drawing ----------------------------------------------------------

  // A redraw keeps the field being typed in focused, with what's in it.
  function render() {
    const active = document.activeElement;
    const kept = active && page.contains(active) && active.dataset.focus
      ? { key: active.dataset.focus, value: active.value, start: active.selectionStart, end: active.selectionEnd }
      : null;

    renderEnergy();
    dishesEl.hidden = view !== "dishes";
    weekEl.hidden = view !== "week";
    ingredientsEl.hidden = view !== "ingredients";
    if (view === "dishes") renderDishes();
    else if (view === "week") renderWeek();
    else renderIngredients();

    if (!kept) return;
    const again = page.querySelector(`[data-focus="${CSS.escape(kept.key)}"]`);
    if (!again) return;
    if ("value" in again && again.tagName !== "SELECT") again.value = kept.value;
    again.focus();
    try {
      if (kept.start != null) again.setSelectionRange(kept.start, kept.end);
    } catch (_) {}
  }

  function renderEnergy() {
    energyEl.replaceChildren(...levels().map(([level, name]) => el("label", {}, [
      el("input", {
        type:     "radio",
        name:     "menu_energy",
        value:    level,
        checked:  board.energy === level,
        onchange: () => setEnergy(level),
      }),
      el("span", { text: name }),
    ])));
  }

  function datalists() {
    const sides = board.dishes.filter((dish) => dish.course !== "entree");
    return [
      el("datalist", { id: "menu-sides" }, sides.map((dish) => el("option", { value: dish.name }))),
      el("datalist", { id: "menu-recipes" }, (links?.recipes || []).map((recipe) => el("option", { value: recipe.title }))),
    ];
  }

  function renderDishes() {
    const sections = board.courses.map((course) => {
      const rows = byCourse(course).flatMap((dish) => {
        const row = dishRow(dish);
        return openId === dish.id ? [row, dishForm(dish)] : [row];
      });
      const add = el("input", {
        type:          "text",
        class:         "menu-add",
        placeholder:   ADD_PROMPTS[course],
        "aria-label":  `Add ${COURSE_NAMES[course].toLowerCase()}`,
        "data-focus":  `add-${course}`,
        autocomplete:  "off",
        onkeydown:     (e) => {
          if (e.key !== "Enter") return;
          e.preventDefault();
          addDish(course, e.target);
        },
      });
      return [
        el("h2", { class: "panel-section-title", text: COURSE_TITLES[course] }),
        el("div", { class: "panel-settings menu-group" }, [...rows, add]),
      ];
    }).flat();
    dishesEl.replaceChildren(...sections, ...datalists());
  }

  // One dot per energy level, filled up to the dish's.
  function effortDots(effort) {
    const label = levels().find(([level]) => level === effort)?.[1] || "";
    return el("span", { class: "menu-effort", title: `${label} effort` }, levels().map(
      ([level]) => el("span", { class: level <= effort ? "menu-dot menu-dot-on" : "menu-dot" }),
    ));
  }

  // "with Pilaf or Veggies + Mashed or Diced": one side from each group.
  function sidesSummary(dish) {
    const groups = dish.side_groups.map((group) => group.map(dishName).filter(Boolean).join(" or ")).filter(Boolean);
    return groups.length ? `with ${groups.join(" + ")}` : "";
  }

  function dishRow(dish) {
    const sides = sidesSummary(dish);
    return el("button", {
      type:            "button",
      class:           `menu-dish-row${openId === dish.id ? " menu-dish-open" : ""}`,
      "aria-expanded": String(openId === dish.id),
      onclick:         () => toggleDish(dish.id),
    }, [
      el("span", { class: "menu-dish-name", text: dish.name }),
      el("span", { class: "menu-dish-marks" }, [
        effortDots(dish.effort),
        dish.meals.length && dish.meals.join() !== "dinner" ? el("span", {
          class: "menu-meal-icons",
          title: dish.meals.map((meal) => MEAL_NAMES[meal]).join(", "),
          text:  dish.meals.map((meal) => MEAL_ICONS[meal]).join(""),
        }) : null,
        dish.recipe_id ? el("i", { class: "ti ti-fa-book menu-faint", title: dish.recipe_title || "Recipe" }) : null,
        dish.calories ? el("span", { class: "menu-faint", text: `${dish.calories} cal` }) : null,
      ]),
      sides ? el("span", { class: "menu-dish-sides", text: sides }) : null,
    ]);
  }

  function segmented(name, choices, current, onPick) {
    return el("div", { class: "panel-segmented", role: "radiogroup" }, choices.map(([value, label]) => el("label", {}, [
      el("input", {
        type:     "radio",
        name,
        value,
        checked:  String(current) === String(value),
        onchange: (e) => onPick(value, e.target.closest(".panel-segmented")),
      }),
      el("span", { text: label }),
    ])));
  }

  function field(label, control, note = null) {
    return el("div", { class: "menu-field" }, [
      el("span", { class: "panel-field-label" }, [label, ...(note ? info(label, note) : [])]),
      control,
    ]);
  }

  function dishForm(dish) {
    const id = dish.id;
    const name = el("input", {
      type:         "text",
      value:        dish.name,
      "data-focus": `name-${id}`,
      "aria-label": "Name",
      onchange:     (e) => save(dish, { name: e.target.value }, [e.target]),
    });

    const course = segmented(`course-${id}`, board.courses.map((c) => [c, COURSE_NAMES[c]]), dish.course, (value, group) => {
      save(dish, { course: value }, group.querySelectorAll("input"));
    });

    const meals = el("div", { class: "panel-pills" }, board.all_meals.map((meal) => el("label", {}, [
      el("input", {
        type:     "checkbox",
        value:    meal,
        checked:  dish.meals.includes(meal),
        onchange: (e) => {
          const pills = e.target.closest(".panel-pills");
          const chosen = Array.from(pills.querySelectorAll("input:checked")).map((input) => input.value);
          save(dish, { meals: chosen }, pills.querySelectorAll("input"));
        },
      }),
      el("span", { text: MEAL_NAMES[meal] }),
    ])));

    const effort = segmented(`effort-${id}`, levels(), dish.effort, (value, group) => {
      save(dish, { effort: value }, group.querySelectorAll("input"));
    });

    const recipe = el("input", {
      type:         "search",
      list:         "menu-recipes",
      value:        dish.recipe_title || "",
      placeholder:  links ? "Link a recipe" : "Loading recipes…",
      "data-focus": `recipe-${id}`,
      "aria-label": "Recipe",
      onchange:     (e) => pickRecipe(dish, e.target),
    });
    const recipeOpen = dish.recipe_url
      ? el("a", { class: "menu-faint menu-recipe-link", href: dish.recipe_url, target: "_blank", rel: "noopener", text: "Open" })
      : null;

    const item = builderSelect(dish);

    const ingredients = dish.recipe_id ? null : field("Ingredients", el("textarea", {
      rows:         4,
      placeholder:  "One per line",
      "data-focus": `ingredients-${id}`,
      text:         dish.ingredients || "",
      onchange:     (e) => save(dish, { ingredients: e.target.value }, [e.target]),
    }), "One per line, with amounts if you like. A dish with a recipe uses the recipe's ingredients instead.");

    const parts = [
      field("Name", name),
      field("Course", course),
      dish.course === "entree"
        ? field("Meals", meals, "The meals it's rolled for.")
        : null,
      field("Effort", effort, "How much energy it takes to make. Rolls match it to the energy for the day."),
      field("Recipe", el("div", { class: "menu-inline" }, [recipe, recipeOpen]), "Its ingredients are checked against the Pantry, and the kitchen can open it."),
      field("Logs as", item, "The item on a Meals page it's logged as, for its calories."),
      ingredients,
      dish.course === "entree" ? sidesEditor(dish) : null,
      el("div", { class: "panel-buttons menu-form-actions" }, [
        el("button", { type: "button", class: "panel-btn panel-btn-danger", text: "Delete", onclick: () => removeDish(dish) }),
      ]),
    ];
    return el("div", { class: "menu-dish-form" }, parts);
  }

  function builderSelect(dish) {
    const select = el("select", {
      "aria-label": "Logs as",
      "data-focus": `item-${dish.id}`,
      onchange:     (e) => {
        const [builder, ...rest] = e.target.value.split("|");
        const attrs = builder ? { meal_builder_id: Number(builder), meal_item: rest.join("|") } : { meal_builder_id: null, meal_item: null };
        save(dish, attrs, [e.target]);
      },
    }, [
      el("option", { value: "", text: "Not logged" }),
      ...(links?.builders || []).map((builder) => el("optgroup", { label: builder.name }, builder.items.map(
        (item) => el("option", { value: `${builder.id}|${item.name}`, text: item.cal ? `${item.name} (${item.cal})` : item.name }),
      ))),
    ]);
    const current = dish.meal_builder_id ? `${dish.meal_builder_id}|${dish.meal_item}` : "";
    if (dish.meal_builder_id && !select.querySelector(`option[value="${CSS.escape(current)}"]`)) {
      select.appendChild(el("option", { value: current, text: dish.meal_item }));
    }
    select.value = current;
    return select;
  }

  function sidesEditor(dish) {
    const groups = dish.side_groups.map((group, index) => sideGroup(dish, group, index));
    if (groupFor === dish.id || !dish.side_groups.length) groups.push(sideGroup(dish, [], dish.side_groups.length));
    return el("div", { class: "menu-field" }, [
      el("div", { class: "panel-field-label menu-sides-head" }, [
        "Sides",
        ...info("Sides", "Each row is one side on the plate, and a roll picks one of its options. Salmon with pilaf or veggies is one row. Steak with pilaf or veggies, and mashed or diced potatoes, is two rows, so it gets two sides."),
        dish.side_groups.length ? el("button", {
          type:    "button",
          class:   "panel-chip menu-small-btn",
          text:    "+ Another side",
          onclick: () => {
            groupFor = dish.id;
            render();
            page.querySelector(`[data-focus="side-${dish.id}-${dish.side_groups.length}"]`)?.focus();
          },
        }) : null,
      ]),
      ...groups,
    ]);
  }

  function sideGroup(dish, group, index) {
    const chips = group.flatMap((sideId, at) => [at ? el("span", { class: "menu-or", text: "or" }) : null, el("span", { class: "panel-chip menu-side-chip" }, [
      dishName(sideId),
      el("button", {
        type:         "button",
        class:        "menu-chip-x",
        "aria-label": `Take ${dishName(sideId)} off`,
        text:         "×",
        onclick:      (e) => removeSide(dish, index, sideId, e.target),
      }),
    ])]).filter(Boolean);
    const add = el("input", {
      type:         "text",
      list:         "menu-sides",
      class:        "menu-side-add",
      placeholder:  group.length ? "or…" : "Add a side",
      "aria-label": "Add a side",
      "data-focus": `side-${dish.id}-${index}`,
      autocomplete: "off",
      onkeydown:    (e) => {
        if (e.key !== "Enter") return;
        e.preventDefault();
        addSide(dish, index, e.target);
      },
    });
    return el("div", { class: "menu-side-group" }, [
      el("span", { class: "menu-side-number", text: `Side ${index + 1}` }),
      ...chips,
      add,
    ]);
  }

  // ---- the week -----------------------------------------------------------

  function renderWeek() {
    const days = board.days || [];
    const range = days.length ? `${days[0].label} – ${days[days.length - 1].label}` : "";
    const head = el("div", { class: "menu-week-head" }, [
      el("button", { type: "button", class: "panel-icon-btn", "aria-label": "Earlier", text: "‹", onclick: () => moveWeek(-WEEK) }),
      el("span", { class: "menu-week-range", text: range }),
      el("button", { type: "button", class: "panel-icon-btn", "aria-label": "Later", text: "›", onclick: () => moveWeek(WEEK) }),
      el("button", { type: "button", class: "panel-chip", text: "🎲 Week", onclick: (e) => roll({ scope: "week", date: weekStart }, e.target) }),
    ]);
    const cards = days.map(dayCard);
    weekEl.replaceChildren(head, el("div", { class: "menu-days" }, cards), shoppingSection());
  }

  function dayCard(day) {
    return el("div", { class: "panel-card menu-day" }, [
      el("div", { class: "menu-day-head" }, [
        el("span", { class: "menu-day-label", text: day.date === board.today ? `Today · ${day.label}` : day.label }),
        el("button", {
          type:         "button",
          class:        "panel-chip menu-small-btn",
          title:        "Roll every meal this day",
          "aria-label": `Roll ${day.label}`,
          text:         "🎲 Day",
          onclick:      (e) => roll({ scope: "day", date: day.date }, e.target),
        }),
      ]),
      ...day.meals.flatMap((meal) => mealRow(meal)),
    ]);
  }

  function mealRow(meal) {
    const key = `${meal.date}|${meal.meal}`;
    const dish = dishById(meal.dish_id);
    const sides = meal.side_ids.map(dishName).filter(Boolean);
    const stays = rollStaysPut(board.plates?.[meal.meal], meal);
    const row = el("div", { class: "menu-meal" }, [
      el("span", { class: "menu-meal-name", text: MEAL_NAMES[meal.meal] }),
      el("button", {
        type:    "button",
        class:   `menu-meal-dish${dish ? "" : " menu-faint"}`,
        onclick: () => {
          pickerKey = pickerKey === key ? null : key;
          render();
        },
      }, [
        dish ? dish.name : "Pick",
        sides.length ? el("span", { class: "menu-meal-sides", text: ` with ${sides.join(", ")}` }) : null,
      ]),
      el("button", {
        type:         "button",
        class:        "panel-row-action",
        title:        stays && board.plates[meal.meal].count === 1 ? `Only one ${MEAL_NAMES[meal.meal].toLowerCase()} on the menu` : "Roll this meal",
        disabled:     stays,
        "aria-label": `Roll ${MEAL_NAMES[meal.meal]}`,
        text:         "🎲",
        onclick:      (e) => roll({ scope: "meal", date: meal.date, meal: meal.meal }, e.target),
      }),
    ]);
    const missing = meal.missing?.length
      ? el("div", { class: "menu-missing", text: `Need ${meal.missing.join(", ")}` })
      : null;
    return [row, missing, pickerKey === key ? mealPicker(meal) : null];
  }

  // Choosing a meal by hand: the entrée, then one side from each of its
  // groups. Each choice saves as it's made.
  function mealPicker(meal) {
    const entrees = byCourse("entree").filter((dish) => dish.meals.includes(meal.meal) || dish.id === meal.dish_id);
    const dish = dishById(meal.dish_id);
    const entree = el("select", {
      "aria-label": "Entrée",
      onchange:     (e) => {
        const chosen = dishById(e.target.value);
        if (!chosen) return saveMeal(meal, null, [], [e.target]);
        saveMeal(meal, chosen.id, chosen.side_groups.map((group) => group[0]), [e.target]);
      },
    }, [
      el("option", { value: "", text: "Nothing planned" }),
      ...entrees.map((option) => el("option", { value: option.id, text: option.name })),
    ]);
    entree.value = dish ? String(dish.id) : "";

    const sides = (dish?.side_groups || []).map((group, index) => {
      const select = el("select", {
        "aria-label": "Side",
        onchange:     (e) => {
          const ids = dish.side_groups.map((other, at) => {
            if (at === index) return Number(e.target.value);
            return other.find((id) => meal.side_ids.includes(id)) || other[0];
          });
          saveMeal(meal, dish.id, ids, [e.target]);
        },
      }, group.map((id) => el("option", { value: id, text: dishName(id) })));
      select.value = String(group.find((id) => meal.side_ids.includes(id)) || group[0]);
      return pickerRow(`Side ${index + 1}`, select);
    });

    return el("div", { class: "menu-picker" }, [pickerRow("Entrée", entree), ...sides]);
  }

  function pickerRow(label, select) {
    return el("label", { class: "menu-picker-row" }, [el("span", { class: "menu-picker-label", text: label }), select]);
  }

  // The list most items go on, named once in the heading; an item going
  // anywhere else names its own.
  function mainList(items) {
    const counts = {};
    items.forEach((item) => { if (item.list_name) counts[item.list_name] = (counts[item.list_name] || 0) + 1; });
    return Object.keys(counts).sort((a, b) => counts[b] - counts[a])[0] || null;
  }

  function shoppingSection() {
    const items = shopping || [];
    const main = mainList(items);
    const rows = items.map((item) => el("div", { class: "menu-shop-row" }, [
      el("span", { class: "menu-shop-text" }, [
        el("span", { class: "menu-shop-name", text: item.name }),
        el("span", { class: "menu-faint menu-shop-for", text: [item.dishes.join(", "), item.list_name !== main && item.list_name].filter(Boolean).join(" · ") }),
      ]),
      item.on_list
        ? el("span", { class: "menu-shop-done", title: "On the list", "aria-label": "On the list", text: "✓" })
        : el("button", {
          type:         "button",
          class:        "panel-row-action menu-shop-add",
          title:        `Add to ${item.list_name || "the list"}`,
          "aria-label": `Add ${item.name}`,
          text:         "+",
          onclick:      (e) => addToList(item, e.target),
        }),
    ]));
    return el("div", {}, [
      el("h2", { class: "panel-section-title" }, [
        "Shopping",
        ...info("Shopping", "What the planned meals need that isn't on hand, by the Stock pages and the marks under Ingredients. Nothing is added until you tap +."),
        main ? el("span", { class: "menu-section-note", text: `+ adds to ${main}` }) : null,
      ]),
      el("div", { class: "panel-settings menu-group" }, rows.length
        ? rows
        : el("div", { class: "panel-empty", text: shopping ? "Nothing to get" : "…" })),
    ]);
  }

  // ---- ingredients -----------------------------------------------------------

  // Why an ingredient counts as on hand or not, in a few words.
  function standing(item) {
    // Its own mark shows as a chip; one it shares with a shorter name says so.
    const shared = item.mark && item.mark.toLowerCase() !== item.name.toLowerCase();
    if (item.by === "stock") return item.on_hand ? `${item.stock} in stock` : "Out of stock";
    if (item.by === "always") return shared ? `Always, as ${item.mark}` : null;
    if (item.by === "never") return shared ? `Never, as ${item.mark}` : null;
    if (item.by === "fresh") return "Fresh";
    return "Kept on hand";
  }

  function ingredientRow(item) {
    const open = ingredientOpen === item.name;
    const marked = ASSUMES.find(([value]) => value === item.assume && value !== "auto");
    const row = el("button", {
      type:            "button",
      class:           "menu-ing-row",
      "aria-expanded": String(open),
      onclick:         () => {
        ingredientOpen = open ? null : item.name;
        render();
      },
    }, [
      el("span", { class: "menu-shop-text" }, [
        el("span", { class: "menu-shop-name", text: item.name }),
        el("span", { class: "menu-faint", text: [standing(item), item.dishes.join(", ")].filter(Boolean).join(" · ") }),
      ]),
      marked ? el("span", { class: "panel-chip menu-mark-chip", text: marked[1] }) : null,
    ]);
    if (!open) return [row];
    const choice = segmented(`assume-${item.name}`, ASSUMES, item.assume, (value, group) => {
      markIngredient(item.name, value, group.querySelectorAll("input"));
    });
    return [row, el("div", { class: "menu-ing-choice" }, choice)];
  }

  function ingredientSection(title, items, empty) {
    return [
      el("h2", { class: "panel-section-title", text: title }),
      el("div", { class: "panel-settings menu-group" }, items.length
        ? items.flatMap(ingredientRow)
        : el("div", { class: "panel-empty", text: empty })),
    ];
  }

  function renderIngredients() {
    if (!ingredients) {
      ingredientsEl.replaceChildren(el("div", { class: "panel-empty", text: "…" }));
      return;
    }
    const needed = ingredients.filter((item) => !item.on_hand);
    const have = ingredients.filter((item) => item.on_hand);
    ingredientsEl.replaceChildren(
      el("p", { class: "menu-ing-intro" }, [
        "How each ingredient counts for shopping",
        ...info("Ingredients", "A Stock page that has the ingredient decides by its count. Otherwise Auto counts fresh things as needed and the rest as on hand, Always counts it on hand, and Never counts it needed. A mark on \"salt\" covers \"kosher salt\" too. Tap one to change it."),
      ]),
      ...ingredientSection("Counted as needed", needed, "Nothing"),
      ...ingredientSection("Counted as on hand", have, ingredients.length ? "Nothing" : "No dish has ingredients yet"),
    );
  }

  async function loadIngredients() {
    try {
      ingredients = (await request(urls.ingredientsUrl)).items || [];
      if (view === "ingredients") render();
    } catch (error) {
      failed(error);
    }
  }

  async function markIngredient(name, assume, controls) {
    busy(controls, true);
    try {
      ingredients = (await request(urls.ingredientsUrl, "PATCH", { name, assume })).items || [];
      shopping = null;
    } catch (error) {
      failed(error);
    } finally {
      busy(controls, false);
      render();
      if (view === "week") loadShopping();
    }
  }

  // ---- saving ---------------------------------------------------------------

  function busy(nodes, on) {
    Array.from(nodes || []).forEach((node) => { node.disabled = on; });
  }

  function replaceDish(saved) {
    const at = board.dishes.findIndex((dish) => dish.id === saved.id);
    if (at === -1) board.dishes.push(saved);
    else board.dishes[at] = saved;
  }

  async function save(dish, attrs, controls) {
    busy(controls, true);
    try {
      replaceDish(await request(`${urls.dishesUrl}/${dish.id}`, "PATCH", { dish: attrs }));
    } catch (error) {
      failed(error);
    } finally {
      busy(controls, false);
      render();
    }
  }

  async function createDish(name, course) {
    const saved = await request(urls.dishesUrl, "POST", { dish: { name, course } });
    replaceDish(saved);
    return saved;
  }

  async function addDish(course, input) {
    const name = input.value.trim();
    if (!name) return;
    input.disabled = true;
    try {
      await createDish(name, course);
      input.value = "";
    } catch (error) {
      failed(error);
    } finally {
      input.disabled = false;
      render();
      page.querySelector(`[data-focus="add-${course}"]`)?.focus();
    }
  }

  async function removeDish(dish) {
    if (!window.confirm(`Delete ${dish.name}?`)) return;
    try {
      await request(`${urls.dishesUrl}/${dish.id}`, "DELETE");
      board.dishes = board.dishes.filter((other) => other.id !== dish.id);
      board.dishes.forEach((other) => {
        other.side_groups = other.side_groups.map((group) => group.filter((id) => id !== dish.id)).filter((group) => group.length);
      });
      openId = null;
    } catch (error) {
      failed(error);
    }
    render();
  }

  function toggleDish(id) {
    openId = openId === id ? null : id;
    groupFor = null;
    render();
    if (openId && !links) loadLinks();
  }

  async function loadLinks() {
    try {
      links = await request(urls.linksUrl);
      render();
    } catch (error) {
      failed(error);
    }
  }

  async function pickRecipe(dish, input) {
    const typed = input.value.trim();
    if (!typed) return save(dish, { recipe_id: null }, [input]);
    const recipe = (links?.recipes || []).find((option) => option.title.toLowerCase() === typed.toLowerCase());
    if (!recipe) {
      failed(new Error(`No recipe is called ${typed}.`));
      input.value = dish.recipe_title || "";
      return null;
    }
    return save(dish, { recipe_id: recipe.id }, [input]);
  }

  // A side by name: one on the menu already, or a new side made for it.
  async function addSide(dish, index, input) {
    const typed = input.value.trim();
    if (!typed) return;
    input.disabled = true;
    try {
      let side = board.dishes.find((other) => other.id !== dish.id && other.course !== "entree" && other.name.toLowerCase() === typed.toLowerCase());
      if (!side) side = await createDish(typed, "side");
      const groups = dish.side_groups.map((group) => group.slice());
      if (index >= groups.length) groups.push([side.id]);
      else if (!groups[index].includes(side.id)) groups[index].push(side.id);
      input.value = "";
      groupFor = null;
      replaceDish(await request(`${urls.dishesUrl}/${dish.id}`, "PATCH", { dish: { side_groups: groups } }));
    } catch (error) {
      failed(error);
    } finally {
      input.disabled = false;
      render();
      page.querySelector(`[data-focus="side-${dish.id}-${index}"]`)?.focus();
    }
  }

  function removeSide(dish, index, sideId, button) {
    const groups = dish.side_groups.map((group, at) => (at === index ? group.filter((id) => id !== sideId) : group));
    save(dish, { side_groups: groups.filter((group) => group.length) }, [button]);
  }

  async function setEnergy(level) {
    const inputs = energyEl.querySelectorAll("input");
    busy(inputs, true);
    try {
      board.energy = (await request(urls.energyUrl, "PATCH", { energy: level })).energy;
    } catch (error) {
      failed(error);
    } finally {
      busy(inputs, false);
      render();
    }
  }

  async function roll(body, button) {
    busy([button], true);
    try {
      board = await request(urls.rollUrl, "POST", { ...body, start: weekStart, days: WEEK });
      pickerKey = null;
      render();
      loadShopping();
    } catch (error) {
      failed(error);
    } finally {
      busy([button], false);
    }
  }

  async function saveMeal(meal, dishId, sideIds, controls) {
    busy(controls, true);
    try {
      board = await request(urls.mealUrl, "PATCH", {
        date:     meal.date,
        meal:     meal.meal,
        dish_id:  dishId,
        side_ids: sideIds,
        start:    weekStart,
        days:     WEEK,
      });
      loadShopping();
    } catch (error) {
      failed(error);
    } finally {
      busy(controls, false);
      render();
    }
  }

  async function addToList(item, button) {
    busy([button], true);
    try {
      const added = await request(urls.shoppingUrl, "POST", { name: item.name, list_id: item.list_id });
      Object.assign(item, added);
    } catch (error) {
      failed(error);
    } finally {
      busy([button], false);
      render();
    }
  }

  async function loadShopping() {
    try {
      const reply = await request(`${urls.shoppingUrl}?start=${weekStart}&days=${WEEK}`);
      shopping = reply.items || [];
      if (view === "week") render();
    } catch (error) {
      failed(error);
    }
  }

  async function moveWeek(days) {
    weekStart = addDays(weekStart, days);
    shopping = null;
    pickerKey = null;
    await refresh();
    loadShopping();
  }

  async function refresh() {
    try {
      board = await request(`${urls.dataUrl}?start=${weekStart}&days=${WEEK}`);
      render();
    } catch (error) {
      failed(error);
    }
  }

  // Another screen changed the menu. Not while something's being typed here:
  // it waits for the field to be left.
  function changedElsewhere() {
    const active = document.activeElement;
    if (active && page.contains(active) && active.matches("input[type=text], input[type=search], textarea")) {
      stale = true;
      return;
    }
    refresh();
    if (view === "week") loadShopping();
    if (view === "ingredients") loadIngredients();
  }

  page.addEventListener("focusout", () => {
    if (!stale) return;
    setTimeout(() => {
      if (page.contains(document.activeElement) && document.activeElement.matches("input, textarea")) return;
      stale = false;
      changedElsewhere();
    }, 0);
  });

  page.querySelectorAll("[data-menu-view]").forEach((radio) => {
    radio.addEventListener("change", () => {
      view = radio.value;
      render();
      if (view === "week" && !shopping) loadShopping();
      if (view === "ingredients") loadIngredients();
    });
  });

  Monitor.subscribe("menu", {
    received: (message) => {
      const data = message?.data ?? message;
      if (data?.changed) changedElsewhere();
    },
  });

  render();
}

if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
else boot();
