// DimeFlo console: talks to the payments API through nginx at /api/.
const API = "/api";
const gbp = new Intl.NumberFormat("en-GB", { style: "currency", currency: "GBP" });
const time = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", second: "2-digit" });

const $ = (id) => document.getElementById(id);
let lastTopTransferId = null;

async function api(path, options = {}) {
  const res = await fetch(API + path, {
    headers: { "content-type": "application/json" },
    ...options,
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(body.error || `Request failed (${res.status})`);
    err.status = res.status;
    throw err;
  }
  return body;
}

// Builds table rows with textContent only, so nothing from the API is ever run as HTML.
function row(cells, className) {
  const tr = document.createElement("tr");
  if (className) tr.className = className;
  for (const { text, cls } of cells) {
    const td = document.createElement("td");
    td.textContent = text;
    if (cls) td.className = cls;
    tr.appendChild(td);
  }
  return tr;
}

function emptyRow(colspan, text) {
  const tr = document.createElement("tr");
  const td = document.createElement("td");
  td.colSpan = colspan;
  td.className = "empty";
  td.textContent = text;
  tr.appendChild(td);
  return tr;
}

// Turns API error messages into plain English for the person using the console.
function friendly(message) {
  if (/exceeds the limit/.test(message)) return "the maximum per transfer is £5,000.";
  if (/insufficient funds/.test(message)) return "not enough money in the sending account.";
  if (/same account/.test(message)) return "choose two different accounts.";
  if (/positive whole number/.test(message)) return "enter a valid amount, e.g. 25.00.";
  return message;
}

async function loadHealth() {
  const pill = $("health");
  try {
    await api("/readyz");
    pill.textContent = "API ready";
    pill.className = "pill pill-ok";
  } catch {
    pill.textContent = "API not ready";
    pill.className = "pill pill-bad";
  }
}

async function loadAccounts() {
  const accounts = await api("/accounts");
  const body = $("accounts-body");
  body.replaceChildren(
    ...(accounts.length
      ? accounts.map((a) =>
          row([
            { text: a.account_number, cls: "mono" },
            { text: a.holder_name },
            { text: gbp.format(a.balance_pence / 100), cls: "num" },
          ])
        )
      : [emptyRow(3, "No accounts yet")])
  );

  const total = accounts.reduce((sum, a) => sum + a.balance_pence, 0);
  $("total").textContent = `Total held: ${gbp.format(total / 100)}`;

  // Fill the dropdowns once, keeping whatever the user already picked.
  for (const id of ["from", "to"]) {
    const select = $(id);
    if (select.options.length === accounts.length) continue;
    const current = select.value;
    select.replaceChildren(
      ...accounts.map((a) => new Option(`${a.account_number} · ${a.holder_name}`, a.account_number))
    );
    if (current) select.value = current;
  }
  if (!$("to").dataset.touched && accounts.length > 1 && $("to").value === $("from").value) {
    $("to").selectedIndex = 1;
  }
}

async function loadTransfers() {
  const transfers = await api("/transfers?limit=15");
  const body = $("transfers-body");
  const newTop = transfers[0]?.id;
  // Count how often each reference appears. More than once = the same payment applied twice.
  const seen = {};
  for (const t of transfers) if (t.client_reference) seen[t.client_reference] = (seen[t.client_reference] || 0) + 1;
  body.replaceChildren(
    ...(transfers.length
      ? transfers.map((t, i) =>
          row(
            [
              { text: time.format(new Date(t.created_at)), cls: "mono" },
              { text: t.from_account, cls: "mono" },
              { text: t.to_account, cls: "mono" },
              { text: gbp.format(t.amount_pence / 100), cls: "num" },
              { text: t.client_reference || "—", cls: "mono" },
              { text: t.status, cls: `status-${t.status}` },
            ],
            [
              seen[t.client_reference] > 1 ? "dup" : "",
              i === 0 && lastTopTransferId && newTop !== lastTopTransferId ? "flash" : "",
            ].join(" ").trim()
          )
        )
      : [emptyRow(6, "No transfers yet. Send one!")])
  );
  for (const tr of body.querySelectorAll("tr.dup")) {
    const tag = document.createElement("span");
    tag.className = "dup-tag";
    tag.textContent = "DUPLICATE";
    tr.lastChild.appendChild(tag);
  }
  lastTopTransferId = newTop;
}

async function refresh() {
  await loadHealth();
  try {
    await Promise.all([loadAccounts(), loadTransfers()]);
  } catch (err) {
    console.error("refresh failed:", err.message);
  }
}

$("to").addEventListener("change", (e) => (e.target.dataset.touched = "1"));

function readForm() {
  const pounds = Number($("amount").value);
  if (!Number.isFinite(pounds) || pounds <= 0) return null;
  return {
    fromAccount: $("from").value,
    toAccount: $("to").value,
    amountPence: Math.round(pounds * 100),
    // One reference per payment. Today the API stores it but doesn't enforce it (SRE-555).
    // Future work: the API uses it as the idempotency key.
    clientReference: `web-${crypto.randomUUID()}`,
  };
}

function setBusy(busy) {
  for (const id of ["send-btn", "retry-btn"]) $(id).disabled = busy;
  $("send-btn").textContent = busy ? "Sending…" : "Send transfer";
}

function showResult(kind, text, transferIds = []) {
  const result = $("result");
  result.className = `result ${kind}`;
  result.textContent = text;
  for (const id of transferIds) {
    const code = document.createElement("code");
    code.textContent = ` Transfer ${id}`;
    result.appendChild(document.createElement("br"));
    result.appendChild(code);
  }
}

const postTransfer = (payment) => api("/transfers", { method: "POST", body: JSON.stringify(payment) });

// Normal send: one request.
async function sendOnce() {
  const payment = readForm();
  if (!payment) return showResult("bad", "Enter an amount greater than £0.");
  setBusy(true);
  try {
    const t = await postTransfer(payment);
    showResult("ok", `Sent ${gbp.format(t.amountPence / 100)} from ${t.fromAccount} to ${t.toAccount}.`, [t.id]);
    $("amount").value = "";
  } catch (err) {
    showResult("bad", `Not sent: ${friendly(err.message)}`);
  } finally {
    setBusy(false);
    await refresh();
  }
}

// Simulated retry: the SAME payment (same reference) sent twice, as a phone would
// after the first reply was lost. A safe API applies it once; an unsafe one twice.
async function sendWithRetry() {
  const payment = readForm();
  if (!payment) return showResult("bad", "Enter an amount greater than £0.");
  setBusy(true);
  try {
    const first = await postTransfer(payment);
    const retry = await postTransfer(payment);
    if (first.id === retry.id) {
      showResult("ok", `Retry handled safely: the payment was applied once (${gbp.format(first.amountPence / 100)}).`, [first.id]);
    } else {
      showResult(
        "warn",
        `Duplicate! The retry created a second transfer, so ${gbp.format((first.amountPence * 2) / 100)} left ${first.fromAccount} instead of ${gbp.format(first.amountPence / 100)}.`,
        [first.id, retry.id]
      );
    }
    $("amount").value = "";
  } catch (err) {
    showResult("bad", `Not sent: ${friendly(err.message)}`);
  } finally {
    setBusy(false);
    await refresh();
  }
}

$("transfer-form").addEventListener("submit", (event) => {
  event.preventDefault();
  sendOnce();
});
$("retry-btn").addEventListener("click", sendWithRetry);

refresh();
setInterval(refresh, 5000);
