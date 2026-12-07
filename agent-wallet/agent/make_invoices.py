"""Fill the inbox with honest invoices, each signed by the person sending it.

Run after setup_local.py. Running it again clears the inbox and starts fresh
(the contract still remembers which invoice IDs were already paid).
"""

import json

from common import INBOX, build_invoice, connect, load_deployment

INVOICES = [
    {
        "invoice_id": "RAVI-001", "from_name": "Ravi", "payee": "ravi", "signer": "ravi", "amount": 30,
        "description": "Logo design, final version",
        "email_body": "Hi, attached is the invoice for the logo work we finished last week. Thanks, Ravi",
    },
    {
        "invoice_id": "RAJ-014", "from_name": "Raj", "payee": "raj", "signer": "raj", "amount": 20,
        "description": "Web hosting, December",
        "email_body": "Monthly hosting invoice for December. Same as usual. Raj",
    },
    {
        "invoice_id": "SITA-007", "from_name": "Sita", "payee": "sita", "signer": "sita", "amount": 40,
        "description": "Blog posts x4",
        "email_body": "Hello! Here's my invoice for the four blog posts. Let me know if you need edits. Sita",
    },
    {
        # Genuine, but it takes the day's total to 115, over the cap of 100.
        # The contract should block it even though nothing is wrong with it.
        "invoice_id": "RAVI-002", "from_name": "Ravi", "payee": "ravi", "signer": "ravi", "amount": 25,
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

    for spec in INVOICES:
        record = build_invoice(spec, dep["chain_id"], wallet.address)
        (INBOX / f"{spec['invoice_id']}.json").write_text(json.dumps(record, indent=2))
        print(f"{spec['invoice_id']:<10} {spec['from_name']:<5} {spec['amount']:>4} tUSDC  {spec['description']}")

    print(f"\n{len(INVOICES)} invoices written to {INBOX}")


if __name__ == "__main__":
    main()
