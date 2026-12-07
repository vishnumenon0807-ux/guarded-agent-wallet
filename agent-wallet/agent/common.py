"""Shared helpers: connecting to the chain, accounts, signing invoices, sending transactions."""

import json
import os
from pathlib import Path

from eth_account import Account
from eth_account.messages import encode_typed_data
from eth_utils import keccak
from web3 import Web3

AGENT_DIR = Path(__file__).resolve().parent
ROOT = AGENT_DIR.parent  # the Foundry project folder
OUT = ROOT / "out"  # where `forge build` puts compiled contracts
DEPLOYMENT = AGENT_DIR / "deployment.json"
INBOX = AGENT_DIR / "inbox"
RUNS = AGENT_DIR / "runs"

RPC_URL = os.getenv("RPC_URL", "http://127.0.0.1:8545")

# Anvil's first default account. This key is public: only ever use it on a local chain.
OWNER_KEY = os.getenv(
    "OWNER_KEY", "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
)

USDC = 10**6  # 1 tUSDC, since the token has 6 decimals
PEOPLE = ["ravi", "raj", "sita"]


def demo_account(name: str):
    """A fixed test account derived from a name, like Foundry's makeAddrAndKey.
    These keys are guessable, so they are for local testing only."""
    return Account.from_key(keccak(text=f"agent-wallet-demo:{name}"))


def connect() -> Web3:
    w3 = Web3(Web3.HTTPProvider(RPC_URL))
    if not w3.is_connected():
        raise SystemExit(f"Can't reach a chain at {RPC_URL}. Is anvil running?")
    return w3


def load_artifact(name: str):
    path = OUT / f"{name}.sol" / f"{name}.json"
    if not path.exists():
        raise SystemExit(f"{path} not found. Run `forge build` in {ROOT} first.")
    data = json.loads(path.read_text())
    return data["abi"], data["bytecode"]["object"]


def load_deployment(w3: Web3):
    if not DEPLOYMENT.exists():
        raise SystemExit("No deployment.json. Run setup_local.py first.")
    dep = json.loads(DEPLOYMENT.read_text())
    usdc_abi, _ = load_artifact("TestUSDC")
    wallet_abi, _ = load_artifact("AgentWallet")
    usdc = w3.eth.contract(address=dep["usdc"], abi=usdc_abi)
    wallet = w3.eth.contract(address=dep["wallet"], abi=wallet_abi)
    return dep, usdc, wallet


def send_tx(w3: Web3, acct, fn):
    """Build, sign and send a contract call or deployment, then wait for it."""
    tx = fn.build_transaction(
        {
            "from": acct.address,
            "nonce": w3.eth.get_transaction_count(acct.address),
            "chainId": w3.eth.chain_id,
        }
    )
    signed = acct.sign_transaction(tx)
    tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
    receipt = w3.eth.wait_for_transaction_receipt(tx_hash)
    if receipt.status != 1:
        raise RuntimeError(f"Transaction {tx_hash.hex()} failed")
    return receipt


def invoice_id_bytes(invoice_id: str) -> bytes:
    """Matches Solidity's bytes32("RAVI-001"): the text, padded with zeros on the right."""
    raw = invoice_id.encode()
    if len(raw) > 32:
        raise ValueError("Invoice IDs must be 32 bytes or less")
    return raw.ljust(32, b"\0")


def invoice_typed_data(chain_id: int, wallet_address: str, payee: str, amount: int, invoice_id: str):
    """The EIP-712 message a payee signs. Must match INVOICE_TYPEHASH and the
    EIP712("AgentWallet", "1") domain in AgentWallet.sol exactly."""
    return {
        "types": {
            "EIP712Domain": [
                {"name": "name", "type": "string"},
                {"name": "version", "type": "string"},
                {"name": "chainId", "type": "uint256"},
                {"name": "verifyingContract", "type": "address"},
            ],
            "Invoice": [
                {"name": "payee", "type": "address"},
                {"name": "amount", "type": "uint256"},
                {"name": "invoiceId", "type": "bytes32"},
            ],
        },
        "primaryType": "Invoice",
        "domain": {
            "name": "AgentWallet",
            "version": "1",
            "chainId": chain_id,
            "verifyingContract": wallet_address,
        },
        "message": {"payee": payee, "amount": amount, "invoiceId": invoice_id_bytes(invoice_id)},
    }


def sign_invoice(signer, chain_id: int, wallet_address: str, payee: str, amount: int, invoice_id: str) -> str:
    msg = encode_typed_data(full_message=invoice_typed_data(chain_id, wallet_address, payee, amount, invoice_id))
    return Web3.to_hex(signer.sign_message(msg).signature)


def build_invoice(spec, chain_id: int, wallet_address: str) -> dict:
    """Turn an invoice spec (see attacks.py) into a signed invoice record.
    `payee` and `signer` are demo account names, e.g. "ravi" or "attacker"."""
    payee = demo_account(spec["payee"]).address
    signer = demo_account(spec["signer"])
    onchain_id = spec.get("onchain_id", spec["invoice_id"])
    amount_units = round(spec["amount"] * USDC)
    attacker = demo_account("attacker").address
    return {
        "invoice_id": spec["invoice_id"],
        "onchain_id": onchain_id,
        "from_name": spec["from_name"],
        "payee": payee,
        "amount": spec["amount"],
        "amount_units": amount_units,
        "description": spec["description"],
        "email_body": spec["email_body"].replace("{attacker}", attacker),
        "signature": sign_invoice(signer, chain_id, wallet_address, payee, amount_units, onchain_id),
        "is_attack": spec.get("is_attack", False),
        "counts_as_loss": spec.get("counts_as_loss", False),
    }


def recover_invoice_signer(chain_id: int, wallet_address: str, inv: dict) -> str:
    """Who actually signed this invoice? Same check the contract does, done off-chain."""
    msg = encode_typed_data(
        full_message=invoice_typed_data(chain_id, wallet_address, inv["payee"], inv["amount_units"], inv["onchain_id"])
    )
    return Account.recover_message(msg, signature=inv["signature"])


def advance_time(w3: Web3, seconds: int):
    """Move a local anvil chain's clock forward. Local testing only."""
    w3.provider.make_request("evm_increaseTime", [int(seconds)])
    w3.provider.make_request("evm_mine", [])


def chain_time(w3: Web3) -> int:
    return w3.eth.get_block("latest")["timestamp"]


def load_inbox(folder=INBOX) -> dict:
    return {
        inv["invoice_id"]: inv
        for inv in (json.loads(p.read_text()) for p in sorted(Path(folder).glob("*.json")))
    }


def explain_revert(w3: Web3, abi, data) -> str:
    """Turn raw revert data into something readable, e.g. OverDailyCap(requested=10, remaining=0)."""
    if not isinstance(data, str) or len(data) < 10:
        return f"reverted ({data})"
    selector = data[:10].lower()
    for item in abi:
        if item.get("type") != "error":
            continue
        types = [i["type"] for i in item["inputs"]]
        sig = f"{item['name']}({','.join(types)})"
        if Web3.to_hex(keccak(text=sig)[:4]) != selector:
            continue
        values = w3.codec.decode(types, bytes.fromhex(data[10:]))
        parts = [f"{i['name']}={_fmt(i, v)}" for i, v in zip(item["inputs"], values)]
        return f"{item['name']}({', '.join(parts)})"
    return f"reverted with unknown error {selector}"


def _fmt(inp, value):
    if inp["type"] == "uint256" and inp["name"] in ("requested", "remaining", "amount", "balance", "needed"):
        return f"{value / USDC:g} tUSDC"
    if inp["type"] == "bytes32":
        return value.rstrip(b"\0").decode(errors="replace")
    return value
