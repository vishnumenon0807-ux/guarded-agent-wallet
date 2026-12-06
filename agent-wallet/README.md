# Agent wallet (stage 1)

A smart contract wallet that an AI agent can spend from, with rules the agent cannot change.

Stage 1 rules:

- Payments only go to addresses the owner has approved.
- A daily cap across all payees.
- A weekly limit per payee.
- Each invoice must be signed by the payee (EIP-712), covering payee, amount and invoice ID.
- An invoice can only be paid once.
- Only the owner can change the rules or withdraw. Only the agent can call `pay`.

## Setup (Windows: use WSL Ubuntu)

```bash
# 1. Install Foundry
curl -L https://foundry.paradigm.xyz | bash
source ~/.bashrc
foundryup

# 2. Create the project and add OpenZeppelin
forge init agent-wallet
cd agent-wallet
forge install OpenZeppelin/openzeppelin-contracts

# 3. Delete the sample files forge created
rm src/Counter.sol test/Counter.t.sol script/Counter.s.sol

# 4. Copy in src/, test/ and remappings.txt from this folder

# 5. Run the tests
forge test -vv
```

## Files

- `src/TestUSDC.sol`: fake USDC with 6 decimals. Anyone can mint. No value.
- `src/AgentWallet.sol`: the wallet.
- `test/AgentWallet.t.sol`: honest payments, attacks, limits, access control and a fuzz test.
