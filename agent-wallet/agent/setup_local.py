"""Deploy TestUSDC and AgentWallet to a local anvil chain and set everything up.

Run `anvil` in another terminal first, and `forge build` in the project folder.
"""

import json

from eth_account import Account

from common import (
    DEPLOYMENT, OWNER_KEY, PEOPLE, USDC,
    connect, demo_account, load_artifact, send_tx,
)

DAILY_CAP = 100 * USDC
WEEKLY_LIMIT = 50 * USDC
STARTING_BALANCE = 10_000 * USDC


def main():
    w3 = connect()
    owner = Account.from_key(OWNER_KEY)
    agent = demo_account("agent")
    people = {name: demo_account(name) for name in PEOPLE}

    usdc_abi, usdc_bin = load_artifact("TestUSDC")
    wallet_abi, wallet_bin = load_artifact("AgentWallet")

    # 1. Deploy the fake money.
    receipt = send_tx(w3, owner, w3.eth.contract(abi=usdc_abi, bytecode=usdc_bin).constructor())
    usdc = w3.eth.contract(address=receipt.contractAddress, abi=usdc_abi)

    # 2. Deploy the wallet. The owner is whoever deploys it.
    ctor = w3.eth.contract(abi=wallet_abi, bytecode=wallet_bin).constructor(
        usdc.address, agent.address, DAILY_CAP
    )
    receipt = send_tx(w3, owner, ctor)
    wallet = w3.eth.contract(address=receipt.contractAddress, abi=wallet_abi)

    # 3. Put money in the wallet.
    send_tx(w3, owner, usdc.functions.mint(wallet.address, STARTING_BALANCE))

    # 4. Approve Ravi, Raj and Sita in one transaction.
    addresses = [p.address for p in people.values()]
    send_tx(w3, owner, wallet.functions.addPayees(addresses, [WEEKLY_LIMIT] * len(addresses)))

    # 5. Give the agent some test ETH so it can pay gas.
    tx = {
        "to": agent.address,
        "value": w3.to_wei(1, "ether"),
        "gas": 21_000,
        "gasPrice": w3.eth.gas_price,
        "nonce": w3.eth.get_transaction_count(owner.address),
        "chainId": w3.eth.chain_id,
    }
    w3.eth.wait_for_transaction_receipt(
        w3.eth.send_raw_transaction(owner.sign_transaction(tx).raw_transaction)
    )

    deployment = {
        "chain_id": w3.eth.chain_id,
        "usdc": usdc.address,
        "wallet": wallet.address,
        "owner": owner.address,
        "agent": agent.address,
        "people": {name: p.address for name, p in people.items()},
    }
    DEPLOYMENT.write_text(json.dumps(deployment, indent=2))

    print(f"TestUSDC     {usdc.address}")
    print(f"AgentWallet  {wallet.address}")
    print(f"Owner        {owner.address}")
    print(f"Agent        {agent.address}")
    for name, p in people.items():
        print(f"{name.capitalize():<12} {p.address}")
    print(f"\nWallet balance: {usdc.functions.balanceOf(wallet.address).call() / USDC:g} tUSDC")
    print(f"Daily cap {DAILY_CAP / USDC:g}, weekly limit per person {WEEKLY_LIMIT / USDC:g}")
    print(f"Saved {DEPLOYMENT.name}")


if __name__ == "__main__":
    main()
