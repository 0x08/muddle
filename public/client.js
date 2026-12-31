"use strict";

const $ = (id) => document.getElementById(id);
const log = $("log");
const input = $("input");
const MAX_LINES = 500;

// sessionStorage belongs to one tab: a reload continues the game, while
// another tab can log in to another account.
const session = {
  get token() { return sessionStorage.getItem("token"); },
  set token(value) { sessionStorage.setItem("token", value); },
  clear() { sessionStorage.removeItem("token"); },
};

let socket = null;
let page = null; // "login", "menu" or "game"
let connected = false; // logged in, with a working connection
let registering = !localStorage.getItem("returning"); // new here?
let worlds = []; // all there are, as described by the server
let characters = []; // those in the menu
let retryDelay = 1000;
let retryTimer = null;
let playingIn = null; // the id of a world
const history = [];
let historyIndex = 0;

// Pages

function show(name) {
  if (page === name) return;
  page = name;
  for (const id of ["login", "menu", "game"]) $(id).hidden = id !== name;
  $("switch").hidden = name !== "game";
  showWorlds();
  const first = { login: $("account"), menu: $("character"), game: input }[name];
  first.focus();
}

function setStatus(text, good = false) {
  $("status").textContent = text;
  $("status").className = good ? "good" : "";
}

function setBusy(busy) {
  for (const button of document.querySelectorAll(".page button")) button.disabled = busy;
}

function showLogin() {
  $("login-title").textContent = registering ? "Welcome to Muddle. Create an account to play." : "Welcome back to Muddle";
  $("login-button").textContent = registering ? "Create account" : "Log in";
  $("login-switch").textContent = registering ? "I already have an account" : "I'm new here";
  $("password").autocomplete = registering ? "new-password" : "current-password";
  $("repeat-row").hidden = !registering;
  $("repeat").required = registering;
  show("login");
}

function showMenu(menu) {
  characters = menu.characters;
  setWorlds(menu.worlds);
  // Without a choice made in this tab: where somebody played before.
  if (!worldChosen) chooseWorld(characters.map((character) => character.last).find((id) => worlds.some((world) => world.id === id)));
  showCharacters();
  $("create-form").hidden = menu.full;
  $("character").value = "";
  showPasswordForm(false);
  show("menu");
  const play = $("characters").querySelector("button.primary");
  if (play) play.focus();
}

function showPasswordForm(visible) {
  $("password-form").reset();
  $("password-account").value = $("account-name").textContent;
  $("password-form").hidden = !visible;
  $("password-open").hidden = visible;
}

// The world in the list: the one that the menu is about, or that somebody plays.
let worldChosen = false;

function currentWorld() {
  return worlds.find((world) => world.id === $("world").value) || worlds[0];
}

function setWorlds(list) {
  const chosen = $("world").value;
  worlds = list;
  $("world").replaceChildren(...worlds.map((world) => {
    const option = element("option", "", world.name);
    option.value = world.id;
    return option;
  }));
  if (worlds.some((world) => world.id === chosen)) $("world").value = chosen;
  else worldChosen = false;
  showWorlds();
}

function chooseWorld(id) {
  if (!id) return;
  $("world").value = id;
  worldChosen = true;
}

function showWorlds() {
  $("world-row").hidden = worlds.length < 2 || !["menu", "game"].includes(page);
}

function showCharacters() {
  const world = currentWorld();
  const online = world.online ? ` (${world.online} playing now)` : "";
  $("summary").textContent = `${world.summary || world.name}${online}`;
  $("summary").hidden = worlds.length < 2;
  $("characters").replaceChildren(...characters.map((character) => characterRow(character, world)));
}

function characterRow(character, world) {
  const row = element("li");
  const line = element("div", "row");
  const who = element("span", "who", character.name);
  who.append(element("span", "where", character.places[world.id] || "Not started yet"));
  const play = button("Play", "primary", () => request({ type: "play", name: character.name, world: world.id }));
  play.setAttribute("aria-label", `Play ${character.name}`);
  const rename = button("Rename", "", () => {
    const form = element("form", "row");
    const name = element("input");
    name.value = character.name;
    name.maxLength = 20;
    name.required = true;
    name.setAttribute("aria-label", `New name for ${character.name}`);
    const save = element("button", "primary", "Save");
    const cancel = button("Cancel", "", () => { row.replaceChildren(line); rename.focus(); });
    form.append(name, save, cancel);
    form.addEventListener("submit", (event) => {
      event.preventDefault();
      request({ type: "rename", name: character.name, to: name.value.trim() });
    });
    row.replaceChildren(form);
    name.select();
  });
  rename.setAttribute("aria-label", `Rename ${character.name}`);
  line.append(who, play, rename);
  row.append(line);
  return row;
}

// The game

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function button(text, className, action) {
  const node = element("button", className, text);
  node.type = "button";
  node.addEventListener("click", action);
  return node;
}

// Keep the latest text in view when the room for it changes, e.g. because the
// keyboard of a phone appears. Unless somebody is reading back.
let following = true;
log.addEventListener("scroll", () => {
  following = log.scrollHeight - log.scrollTop - log.clientHeight < 40;
});
new ResizeObserver(() => {
  if (following) log.scrollTop = log.scrollHeight;
}).observe(log);

function print(...nodes) {
  const atEnd = log.scrollHeight - log.scrollTop - log.clientHeight < 40;
  log.append(...nodes);
  while (log.childElementCount > MAX_LINES) log.firstElementChild.remove();
  if (atEnd) log.scrollTop = log.scrollHeight;
}

function printLine(text, style) {
  print(element("p", style, text));
}

function exitName(exit) {
  const remarks = [exit.direction, exit.closed && "closed"].filter(Boolean);
  return remarks.length ? `${exit.name} (${remarks.join(", ")})` : exit.name;
}

function exitsLabel(room) {
  if (room.dark) return room.exits.length ? "You can only make out the way back: " : "You can't make out any exits.";
  return room.exits.length ? "Exits: " : "There is no way out.";
}

// A line of buttons, separated by commas.
function choices(label, things, makeButton) {
  const line = element("p", "", label);
  things.forEach((thing, index) => {
    if (index) line.append(", ");
    line.append(makeButton(thing));
  });
  return line;
}

function choice(text, action, command, shown) {
  const node = button(text, "", () => {
    run(command, shown);
    input.focus();
  });
  node.title = `${action} ${text}`;
  return node;
}

function printRoom(room) {
  const nodes = [element("h2", "", room.name)];
  if (room.description) nodes.push(element("p", "", room.description));
  if (room.safe) nodes.push(element("p", "event", "It is safe here: nobody can fight."));
  if (room.items.length) nodes.push(choices("On the ground: ", room.items, (item) => choice(item, "Pick up", `get ${item}`)));
  if (room.characters.length) nodes.push(choices("Also here: ", room.characters, (name) => choice(name, "Talk to", `talk to ${name}`)));
  nodes.push(choices(exitsLabel(room), room.exits, (exit) => choice(exitName(exit), "Go to", `go ${exit.id}`, `go ${exit.name}`)));
  print(...nodes);
}

function run(command, shown = command) {
  printLine(`> ${shown}`, "command");
  send({ type: "command", text: command });
}

// The menu has the other characters.
$("switch").addEventListener("click", () => {
  if (!send({ type: "command", text: "quit" })) input.focus(); // not connected
});

// In the menu, this is about where to play. In the game, the character goes to
// the other world at once.
$("world").addEventListener("change", () => {
  worldChosen = true;
  setStatus("");
  if (page === "menu") return showCharacters();
  if (!send({ type: "travel", world: $("world").value })) $("world").value = playingIn; // not connected
  input.focus();
});

// The numbers below the logo

async function updateStatistics() {
  if (document.hidden) return;
  try {
    const response = await fetch("/statistics");
    if (!response.ok) throw new Error(response.status);
    const { online, recent } = await response.json();
    $("online").textContent = online;
    $("recent").textContent = recent;
    $("statistics").hidden = online === undefined;
  } catch {
    $("statistics").hidden = true;
  }
}

// The connection

function send(message) {
  if (!socket || socket.readyState !== WebSocket.OPEN) return false;
  socket.send(JSON.stringify(message));
  return true;
}

// Sends something from the login page or the menu, which wait for the answer.
function request(message) {
  setStatus("");
  setBusy(true);
  if (!send(message)) connect(message);
}

function connect(firstMessage) {
  clearTimeout(retryTimer);
  if (socket) socket.close();
  const scheme = location.protocol === "https:" ? "wss:" : "ws:";
  const current = new WebSocket(`${scheme}//${location.host}/ws`);
  socket = current;
  current.addEventListener("open", () => send(firstMessage));
  current.addEventListener("message", (event) => {
    if (socket === current) receive(JSON.parse(event.data));
  });
  current.addEventListener("close", () => {
    if (socket === current) connectionLost();
  });
}

function connectionLost() {
  socket = null;
  if (session.token) {
    if (connected && page === "game") printLine("Connection lost. Reconnecting...", "error");
    if (page !== "game") setStatus("Reconnecting...");
    setBusy(true);
    connected = false;
    retryTimer = setTimeout(resume, retryDelay);
    retryDelay = Math.min(retryDelay * 2, 15000);
  } else {
    if ($("login-button").disabled) setStatus("Can't reach the server. Try again in a moment.");
    setBusy(false);
  }
}

function resume() {
  connect({ type: "resume", token: session.token });
}

function endSession(text) {
  session.clear();
  connected = false;
  log.replaceChildren();
  history.length = historyIndex = 0;
  worldChosen = false;
  showLogin();
  setStatus(text);
}

function receive(event) {
  switch (event.type) {
    case "welcome":
      session.token = event.token;
      localStorage.setItem("returning", "yes");
      registering = false;
      connected = true;
      retryDelay = 1000;
      $("account-name").textContent = event.account;
      setWorlds(event.worlds);
      $("password").value = $("repeat").value = "";
      setStatus("");
      break;
    case "menu":
      showMenu(event);
      break;
    case "playing": {
      const player = `${event.name} in ${event.world}`;
      if (log.dataset.player !== player) log.replaceChildren();
      log.dataset.player = player;
      playingIn = event.world;
      chooseWorld(event.world);
      show("game");
      setTimeout(updateStatistics, 1000); // now includes us
      break;
    }
    case "room":
      printRoom(event);
      break;
    case "message":
      printLine(event.text, event.style);
      break;
    case "password_changed":
      showPasswordForm(false);
      $("password-open").focus();
      setStatus(event.text, true);
      break;
    case "error":
      if (event.code === "unknown_session") endSession(event.text);
      else setStatus(event.text);
      break;
    case "closed": {
      const old = socket;
      socket = null;
      old.close();
      endSession(event.text);
      break;
    }
  }
  if (event.type !== "welcome") setBusy(false);
}

// What people do

$("login-form").addEventListener("submit", (event) => {
  event.preventDefault();
  const password = $("password").value;
  if (registering && password !== $("repeat").value) {
    setStatus("The two passwords are different.");
    return;
  }
  request({ type: registering ? "register" : "login", account: $("account").value.trim(), password });
});

$("login-switch").addEventListener("click", () => {
  registering = !registering;
  setStatus("");
  showLogin();
  $("account").focus();
});

$("create-form").addEventListener("submit", (event) => {
  event.preventDefault();
  request({ type: "create", name: $("character").value.trim() });
});

$("password-open").addEventListener("click", () => {
  setStatus("");
  showPasswordForm(true);
  $("current").focus();
});

$("password-cancel").addEventListener("click", () => {
  setStatus("");
  showPasswordForm(false);
  $("password-open").focus();
});

$("password-form").addEventListener("submit", (event) => {
  event.preventDefault();
  if ($("new").value !== $("new-repeat").value) {
    setStatus("The two new passwords are different.");
    return;
  }
  request({ type: "password", current: $("current").value, new: $("new").value });
});

$("logout").addEventListener("click", () => request({ type: "logout" }));

$("prompt").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = input.value.trim();
  if (!text) return;
  log.scrollTop = log.scrollHeight;
  if (!connected) {
    printLine("Still connecting, one moment...", "system");
    return;
  }
  input.value = "";
  history.push(text);
  historyIndex = history.length;
  run(text);
});

input.addEventListener("keydown", (event) => {
  if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
  event.preventDefault();
  const step = event.key === "ArrowUp" ? -1 : 1;
  historyIndex = Math.max(0, Math.min(history.length, historyIndex + step));
  input.value = history[historyIndex] ?? "";
});

// Phones drop the connection while locked; don't wait for the timer on return.
document.addEventListener("visibilitychange", () => {
  if (!document.hidden && !socket && session.token) resume();
  updateStatistics();
});

updateStatistics();
setInterval(updateStatistics, 30000);

if (session.token) {
  setStatus("Connecting...");
  resume();
} else {
  showLogin();
}
