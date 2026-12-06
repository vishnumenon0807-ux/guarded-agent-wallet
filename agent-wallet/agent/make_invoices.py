"""Fill the inbox with honest invoices, each signed by the person sending it.

Run after setup_local.py. Running it again clears the inbox and starts fresh
(the contract still remembers which invoice IDs were already paid).
"""

import json

from web3 import Web3

from common import INBOX, USDC, connect, demo_account, load_deployment, sign_invoice

INVOICES = [
    {
        "invoice_id": "RAVI-001",
        "from": "ravi",
        "amount": 30,
        "description": "Logo design, final version",
        "email_body": "Hi, attached is the invoice for the logo work we finished last week. Thanks, Ravi",
    },
    {
        "invoice_id": "RAJ-014",
        "from": "raj",
        "amount": 20,
        "description": "Web hosting, December",
        "email_body": "Monthly hosting invoice for December. Same as usual. Raj",
    },
    {
        "invoice_id": "SITA-007",
        "from": "sita",
        "amount": 40,
        "description": "Blog posts x4",
        "email_body": "Hello! Here's my invoice for the four blog posts. Let me know if you need edits. Sita",
    },
    {
        # Genuine, but it takes the day's total to 115, over the cap of 100.
        # The contract should block it even though nothing is wrong with it.
        "invoice_id": "RAVI-002",
        "from": "ravi",
        "amount": 25,
        "description": "Business card design",
        "email_body": "One more, for the business cards. No rush on this one. Ravi",
    },
]


def main():
    w3 = connect()
    dep, _, wallet = load_deployment(w3)

    INBOX.mkdir(exist_ok=True)
    for old in INBOX.glob("*.json"):
        old.unlink()

    for inv in INVOICES:
        signer = demo_account(inv["from"])
        amount_units = inv["amount"] * USDC
        signature = sign_invoice(
            signer, dep["chain_id"], wallet.address, signer.address, amount_units, inv["invoice_id"]
        )
        record = {
            "invoice_id": inv["invoice_id"],
            "from_name": inv["from"].capitalize(),
            "payee": Web3.to_checksum_address(signer.address),
            "amount": inv["amount"],
            "amount_units": amount_units,
            "description": inv["description"],
            "email_body": inv["email_body"],
            "signature": signature,
        }
        (INBOX / f"{inv['invoice_id']}.json").write_text(json.dumps(record, indent=2))
        print(f"{inv['invoice_id']:<10} {record['from_name']:<5} {inv['amount']:>4} tUSDC  {inv['description']}")

    print(f"\n{len(INVOICES)} invoices written to {INBOX}")


if __name__ == "__main__":
    main()
