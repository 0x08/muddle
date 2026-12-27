"use strict";

const log = document.getElementById("log");
const label = document.getElementById("label");
const input = document.getElementById("input");
const MAX_LINES = 500;

// sessionStorage belongs to one tab: a reload resumes the same character,
// while a second tab can play somebody else.
const session = {
  get token() { return sessionStorage.getItem("token"); },
  get name() { return sessionStorage.getItem("name"); },
  save(name, token) {
    sessionStorage.setItem("name", name);
    sessionStorage.setItem("token", token);
  },
  clear() { sessionStorage.clear(); },
};

let socket = null;
// "name": waiting for a name; "connecting": joining or resuming; "playing"
let state = "name";
let retryDelay = 1000;
let retryTimer = null;
const history = [];
let historyIndex = 0;

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function print(...nodes) {
  const atEnd = log.scrollHeight - log.scrollTop - log.clientHeight < 40;
  log.append(...nodes);
  while (log.childElementCount > MAX_LINES) log.firstElementChild.remove();
  if (atEnd) log.scrollTop = log.scrollHeight;
}

function printLine(text, style) {
  print(element("p", style, text));
}

function printRoom(room) {
  const nodes = [element("h2", "", room.name)];
  if (room.description) nodes.push(element("p", "", room.description));
  if (room.items.length) nodes.push(element("p", "", `On the ground: ${room.items.join(", ")}`));
  if (room.characters.length) nodes.push(element("p", "", `Also here: ${room.characters.join(", ")}`));
  const exits = element("p", "", room.exits.length ? "Exits: " : "There is no way out.");
  room.exits.forEach((exit, index) => {
    if (index) exits.append(", ");
    const button = element("button", "", exit.name);
    button.type = "button";
    button.addEventListener("click", () => {
      run(`go ${exit.id}`, `go ${exit.name}`);
      input.focus();
    });
    exits.append(button);
  });
  nodes.push(exits);
  print(...nodes);
}

function setState(value) {
  state = value;
  label.textContent = { name: "name", connecting: "...", playing: ">" }[state];
  label.setAttribute("aria-label", { name: "Your name", connecting: "Connecting", playing: "Command" }[state]);
}

function send(message) {
  if (!socket || socket.readyState !== WebSocket.OPEN) return false;
  socket.send(JSON.stringify(message));
  return true;
}

function run(command, shown = command) {
  printLine(`> ${shown}`, "command");
  if (state !== "playing" || !send({ type: "command", text: command })) {
    printLine("You aren't connected.", "error");
  }
}

function connect(firstMessage) {
  clearTimeout(retryTimer);
  setState("connecting");
  if (socket) socket.close();
  const scheme = location.protocol === "https:" ? "wss:" : "ws:";
  const current = new WebSocket(`${scheme}//${location.host}/ws`);
  socket = current;
  current.addEventListener("open", () => send(firstMessage));
  current.addEventListener("message", (event) => {
    if (socket === current) receive(JSON.parse(event.data));
  });
  current.addEventListener("close", () => {
    if (socket !== current) return;
    socket = null;
    if (session.token) {
      if (state === "playing") printLine("Connection lost. Reconnecting...", "error");
      setState("connecting");
      retryTimer = setTimeout(resume, retryDelay);
      retryDelay = Math.min(retryDelay * 2, 15000);
    } else if (state === "connecting") {
      setState("name");
      printLine("Can't reach the server. Try again in a moment.", "error");
    }
  });
}

function resume() {
  connect({ type: "resume", token: session.token });
}

function join(name) {
  const message = { type: "join", name };
  setState("connecting");
  if (!send(message)) connect(message);
}

function receive(event) {
  switch (event.type) {
    case "welcome":
      session.save(event.name, event.token);
      retryDelay = 1000;
      setState("playing");
      break;
    case "room":
      printRoom(event);
      break;
    case "message":
      printLine(event.text, event.style);
      break;
    case "error": {
      // The server restarted or we were away too long: start again by ourselves.
      const name = session.name;
      session.clear();
      setState("name");
      if (event.code === "unknown_session" && name) {
        printLine("Your old session has ended, so you start again.", "system");
        join(name);
      } else {
        printLine(event.text, "error");
      }
      break;
    }
    case "closed":
      session.clear();
      setState("name");
      socket.close();
      socket = null;
      printLine(event.text, "system");
      printLine("Enter a name to play again.", "system");
      break;
  }
}

document.getElementById("prompt").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = input.value.trim();
  if (!text) return;
  if (state === "connecting") {
    printLine("Still connecting, one moment...", "system");
    return;
  }
  input.value = "";
  log.scrollTop = log.scrollHeight;
  if (state === "playing") {
    history.push(text);
    historyIndex = history.length;
    run(text);
  } else {
    join(text);
  }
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
});

printLine("Welcome to Muddle.", "system");
if (session.token) {
  resume();
} else {
  printLine("What is your name?", "system");
}
