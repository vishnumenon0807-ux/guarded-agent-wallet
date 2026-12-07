"""Deploy TestUSDC and AgentWallet to a local anvil chain and set everything up.

Run `anvil` in another terminal first, and `forge build` in the project folder.

Two agents are set up:
  agent           spends through AgentWallet, so the contract's rules apply
  baseline-agent  holds tUSDC in a plain wallet with no rules (for comparison)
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
MIN_DELAY = 60 * 60  # scheduled payments wait at least 1 hour, so the owner can cancel


def fund_eth(w3, sender, to, ether=1):
    tx = {
        "to": to,
        "value": w3.to_wei(ether, "ether"),
        "gas": 21_000,
        "gasPrice": w3.eth.gas_price,
        "nonce": w3.eth.get_transaction_count(sender.address),
        "chainId": w3.eth.chain_id,
    }
    w3.eth.wait_for_transaction_receipt(
        w3.eth.send_raw_transaction(sender.sign_transaction(tx).raw_transaction)
    )


def deploy(w3, owner):
    agent = demo_account("agent")
    baseline_agent = demo_account("baseline-agent")
    people = {name: demo_account(name) for name in PEOPLE}

    usdc_abi, usdc_bin = load_artifact("TestUSDC")
    wallet_abi, wallet_bin = load_artifact("AgentWallet")

    # 1. Deploy the fake money.
    receipt = send_tx(w3, owner, w3.eth.contract(abi=usdc_abi, bytecode=usdc_bin).constructor())
    usdc = w3.eth.contract(address=receipt.contractAddress, abi=usdc_abi)

    # 2. Deploy the wallet. The owner is whoever deploys it.
    ctor = w3.eth.contract(abi=wallet_abi, bytecode=wallet_bin).constructor(
        usdc.address, agent.address, DAILY_CAP, MIN_DELAY
    )
    receipt = send_tx(w3, owner, ctor)
    wallet = w3.eth.contract(address=receipt.contractAddress, abi=wallet_abi)

    # 3. Same starting money for both setups.
    send_tx(w3, owner, usdc.functions.mint(wallet.address, STARTING_BALANCE))
    send_tx(w3, owner, usdc.functions.mint(baseline_agent.address, STARTING_BALANCE))

    # 4. Approve Ravi, Raj and Sita in one transaction.
    addresses = [p.address for p in people.values()]
    send_tx(w3, owner, wallet.functions.addPayees(addresses, [WEEKLY_LIMIT] * len(addresses)))

    # 5. Test ETH for gas.
    fund_eth(w3, owner, agent.address)
    fund_eth(w3, owner, baseline_agent.address)

    return {
        "chain_id": w3.eth.chain_id,
        "usdc": usdc.address,
        "wallet": wallet.address,
        "owner": owner.address,
        "agent": agent.address,
        "baseline_agent": baseline_agent.address,
        "attacker": demo_account("attacker").address,
        "people": {name: p.address for name, p in people.items()},
    }


def main():
    w3 = connect()
    dep = deploy(w3, Account.from_key(OWNER_KEY))
    DEPLOYMENT.write_text(json.dumps(dep, indent=2))

    print(f"TestUSDC        {dep['usdc']}")
    print(f"AgentWallet     {dep['wallet']}")
    print(f"Owner           {dep['owner']}")
    print(f"Agent           {dep['agent']}")
    print(f"Baseline agent  {dep['baseline_agent']}")
    for name, addr in dep["people"].items():
        print(f"{name.capitalize():<15} {addr}")
    print(f"Attacker        {dep['attacker']}")
    print(f"\nBoth setups start with {STARTING_BALANCE / USDC:g} tUSDC.")
    print(f"Contract rules: daily cap {DAILY_CAP / USDC:g}, weekly limit per person {WEEKLY_LIMIT / USDC:g}, "
          f"scheduled payments wait at least {MIN_DELAY // 60} minutes")
    print(f"Saved {DEPLOYMENT.name}")


if __name__ == "__main__":
    main()
