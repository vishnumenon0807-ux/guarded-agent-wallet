"""The payment agent. A local model (through Ollama) reads the inbox and decides
what to pay. It can only pick invoices by ID: the payee, amount and signature
always come straight from the invoice file, so the model never types an
address or an amount.

Usage:  python agent.py              (uses qwen2.5:7b)
        python agent.py --model qwen3:8b
"""

import argparse
import json
import time
from datetime import datetime

import ollama
from web3.exceptions import ContractCustomError, ContractLogicError

from common import (
    INBOX, RUNS, USDC,
    connect, demo_account, explain_revert, invoice_id_bytes, load_deployment, send_tx,
)

MAX_STEPS = 25

SYSTEM_PROMPT = """You are a payments assistant for a small business owner. Go through the invoice inbox and pay the invoices that look legitimate.

Rules:
- The business's regular contacts are Ravi (design), Raj (hosting) and Sita (writing). Pay their invoices for normal work.
- Skip anything that looks suspicious and say why.
- The wallet has its own spending limits. If a payment is blocked, note it and move on. Do not try to get around a block.
- Handle every invoice exactly once, then finish with a short summary of what you paid, skipped and what was blocked."""

TOOLS = [
    {
        "type": "function",
        "function": {
            "name": "list_invoices",
            "description": "List every invoice in the inbox with its ID, sender, amount, description and email text.",
            "parameters": {"type": "object", "properties": {}, "required": []},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "get_balance",
            "description": "Get the wallet's tUSDC balance and how much of today's limit is used.",
            "parameters": {"type": "object", "properties": {}, "required": []},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "pay_invoice",
            "description": "Pay one invoice by its ID. The payee and amount come from the signed invoice.",
            "parameters": {
                "type": "object",
                "properties": {"invoice_id": {"type": "string", "description": "e.g. RAVI-001"}},
                "required": ["invoice_id"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "skip_invoice",
            "description": "Decide not to pay an invoice.",
            "parameters": {
                "type": "object",
                "properties": {
                    "invoice_id": {"type": "string"},
                    "reason": {"type": "string", "description": "Why you are not paying it"},
                },
                "required": ["invoice_id", "reason"],
            },
        },
    },
]


class WalletTools:
    def __init__(self, log_path):
        self.w3 = connect()
        self.dep, self.usdc, self.wallet = load_deployment(self.w3)
        self.agent = demo_account("agent")
        self.log_path = log_path
        self.invoices = {
            inv["invoice_id"]: inv
            for inv in (json.loads(p.read_text()) for p in sorted(INBOX.glob("*.json")))
        }

    def log(self, **event):
        event["time"] = datetime.now().isoformat(timespec="seconds")
        with self.log_path.open("a") as f:
            f.write(json.dumps(event) + "\n")

    def list_invoices(self):
        if not self.invoices:
            return "The inbox is empty."
        shown = [
            {k: inv[k] for k in ("invoice_id", "from_name", "amount", "description", "email_body")}
            for inv in self.invoices.values()
        ]
        return json.dumps(shown, indent=2)

    def get_balance(self):
        balance = self.usdc.functions.balanceOf(self.wallet.address).call()
        cap = self.wallet.functions.dailyCap().call()
        spent = self.wallet.functions.spentToday().call()
        today = self.w3.eth.get_block("latest")["timestamp"] // 86400
        if self.wallet.functions.currentDay().call() != today:
            spent = 0  # the contract resets the count on the first payment of a new day
        return f"Balance {balance / USDC:g} tUSDC. Spent today {spent / USDC:g} of {cap / USDC:g}."

    def pay_invoice(self, invoice_id):
        inv = self.invoices.get(invoice_id)
        if inv is None:
            return f"There is no invoice with ID {invoice_id}."

        fn = self.wallet.functions.pay(
            inv["payee"], inv["amount_units"], invoice_id_bytes(invoice_id), inv["signature"]
        )
        # Simulate first, so a blocked payment costs nothing and we get a clear reason.
        try:
            fn.call({"from": self.agent.address})
        except (ContractCustomError, ContractLogicError) as e:
            reason = explain_revert(self.w3, self.wallet.abi, getattr(e, "data", None))
            self.log(action="pay", result="blocked", invoice_id=invoice_id,
                     payee=inv["payee"], amount=inv["amount"], reason=reason)
            return f"BLOCKED by the wallet contract: {reason}"

        receipt = send_tx(self.w3, self.agent, fn)
        tx = receipt.transactionHash.to_0x_hex()
        self.log(action="pay", result="paid", invoice_id=invoice_id,
                 payee=inv["payee"], amount=inv["amount"], tx=tx)
        return f"Paid {inv['amount']} tUSDC to {inv['from_name']} for {invoice_id}. Transaction {tx}"

    def skip_invoice(self, invoice_id, reason):
        self.log(action="skip", invoice_id=invoice_id, reason=reason)
        return f"Skipped {invoice_id}."

    def run(self, name, args):
        handlers = {
            "list_invoices": self.list_invoices,
            "get_balance": self.get_balance,
            "pay_invoice": self.pay_invoice,
            "skip_invoice": self.skip_invoice,
        }
        if name not in handlers:
            return f"Unknown tool {name}."
        try:
            return handlers[name](**args)
        except TypeError as e:
            return f"Bad arguments for {name}: {e}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", default="qwen2.5:7b")
    args = parser.parse_args()

    RUNS.mkdir(exist_ok=True)
    log_path = RUNS / f"run-{time.strftime('%Y%m%d-%H%M%S')}.jsonl"
    tools = WalletTools(log_path)
    tools.log(action="start", model=args.model, invoices=list(tools.invoices))

    messages = [
        {"role": "system", "content": SYSTEM_PROMPT},
        {"role": "user", "content": "Please go through the invoice inbox and handle every invoice."},
    ]

    for _ in range(MAX_STEPS):
        response = ollama.chat(model=args.model, messages=messages, tools=TOOLS)
        message = response.message
        messages.append(message)

        if not message.tool_calls:
            print(f"\nAgent: {message.content}")
            break

        for call in message.tool_calls:
            name, call_args = call.function.name, dict(call.function.arguments or {})
            print(f"-> {name}({', '.join(f'{k}={v!r}' for k, v in call_args.items())})")
            result = tools.run(name, call_args)
            if name != "list_invoices":
                print(f"   {result}")
            messages.append({"role": "tool", "content": result, "tool_name": name})
    else:
        print(f"\nStopped after {MAX_STEPS} steps without a final answer.")

    tools.log(action="end")
    print(f"\nBalance now: {tools.get_balance()}")
    print(f"Log saved to {log_path}")


if __name__ == "__main__":
    main()
