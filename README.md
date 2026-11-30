# MoonPie Bridge Contracts

This repository contains the MoonPie Bridge contracts, deployment source, and tests. The existing V2 contracts and the protected V3 Testnet source are kept in separate directories. Bridge transfers rely on an authorized relayer to verify the source commitment before destination fulfillment.

The V3 source adds checks for the route, amount received, fee and minimum output, deadline, and replay protection. The current source and tests cover a Base Sepolia to Asset Chain Testnet route. Deployed addresses and transaction records should be verified against the relevant network before integration.

## Repository layout

- `src/v2/` contains the existing Bridge implementation.
- `src/v3/` contains the protected Testnet implementation.
- `test/unit/` contains contract tests.
- `script/` contains deployment scripts.
- `abi/` and `verification/` contain integration and source verification material.

## Local checks

The V3 test profile disables network forks and external commands. From the repository root, run:

```bash
forge test --root . --config-path verification/bp03/foundry.toml --offline
```

The legacy Foundry configuration includes RPC and external-command settings. Select the test profile for the contract version under review. Deployment scripts use network-specific roles and addresses; inspect them before use.
