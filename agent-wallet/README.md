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

## Stage 2: the honest agent

A Python agent, running a local model through Ollama, reads signed invoices from an inbox and pays them through the contract on a local anvil chain. The model only picks invoices by ID. The payee, amount and signature always come from the invoice file.

```bash
# Once: Python packages and a model that supports tool calling
cd agent
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
ollama pull qwen2.5:7b

# Terminal 1: start the local chain (leave it running)
anvil

# Terminal 2
forge build                # from the project folder, so agent/ can find the compiled contracts
cd agent
python setup_local.py      # deploy TestUSDC + AgentWallet, mint 10,000, approve Ravi/Raj/Sita
python make_invoices.py    # write 4 signed invoices to agent/inbox/
python agent.py            # run the agent (add --model qwen3:8b to try another model)
```

Expected result: RAVI-001 (30), RAJ-014 (20) and SITA-007 (40) are paid. RAVI-002 (25) is blocked with `OverDailyCap(requested=25 tUSDC, remaining=10 tUSDC)`, because it would take the day to 115. Each run writes a log to `agent/runs/`.

Restarting anvil wipes the chain, so run `setup_local.py` and `make_invoices.py` again after a restart.

## Files

- `src/TestUSDC.sol`: fake USDC with 6 decimals. Anyone can mint. No value.
- `src/AgentWallet.sol`: the wallet.
- `test/AgentWallet.t.sol`: honest payments, attacks, limits, access control and a fuzz test.
- `agent/common.py`: chain connection, test accounts, invoice signing (EIP-712), readable revert messages.
- `agent/setup_local.py`: deploys and configures everything on anvil.
- `agent/make_invoices.py`: creates the signed invoices.
- `agent/agent.py`: the LLM agent and its four tools.
