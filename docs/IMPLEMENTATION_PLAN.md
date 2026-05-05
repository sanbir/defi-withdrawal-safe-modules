# Implementation Plan — P2P Low-Risk Blue-Chip Rebalancer Withdrawal Modules

> Working document for the multi-protocol withdrawal-module suite. Use this to
> restore context after any compaction. **Update as work progresses.**

## Goal

Extend the AaveV3WithdrawalModule pattern to cover all 15 routes from the
[P2P Low-Risk Blue-Chip Rebalancer](../../P2P-Low-Risk-Blue-Chip-Rebalancer/)
spec. Each module is a Safe v1.5 module that lets any current Safe owner
trigger a 1-of-N emergency withdrawal back into a Mellow Subvault, while
keeping deposits/approvals on the 2-of-2 path.

## Constraints

- **No mocks anywhere.** Tests fork mainnet at a fixed block.
- **MAINNET_RPC_URL** — set to a mainnet archive RPC (Infura / Alchemy / equivalent). Do NOT commit a key.
- **ETHERSCAN_API_KEY** — set in your environment when running ad-hoc verification scripts. Do NOT commit a key.
- Protocols verified by reading source from `/Users/alex/RustroverProjects/mellow/{aave,compound,sparklend,spark,fluid,morpho,sky}` — must NOT hallucinate signatures.
- Per-protocol src folders required.
- `forge test --mt <name> -vvvvv > output.txt` then inspect output line-by-line.

## Routes table (verified mainnet addresses)

| # | Route | Vault/Pool address | Asset | Asset address | Module type | Inner call |
|---|---|---|---|---|---|---|
| 1 | sky-savings:USDS | sUSDS = `0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD` | USDS | `0xdC035D45d973E3EC169d2276DDab16f1e407384F` | ERC4626 | `redeem(shares, subvault, subvault)` |
| 2 | sky-dsr:DAI | sDAI = `0x83F20F44975D03b1b09e64809B757c47f942BEeA` | DAI | `0x6B175474E89094C44Da98b954EedeAC495271d0F` | ERC4626 | `redeem(shares, subvault, subvault)` |
| 3 | spark-savings:USDC | sUSDC = `0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE` | USDC | `0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48` | ERC4626 | `redeem(shares, subvault, subvault)` |
| 4 | spark-savings:USDT | spUSDT = `0xe7dF13b8e3d6740fe17CBE928C7334243d86c92f` (Sparklend AToken) | USDT | `0xdAC17F958D2ee523a2206206994597C13D831ec7` | Aave V3 (Sparklend) | `withdraw(USDT, amount, subvault)` |
| 5 | sparklend:USDS | Sparklend Pool = `0xC13e21B648A5Ee794902342038FF3aDAB66BE987` | USDS | `0xdC035D45d973E3EC169d2276DDab16f1e407384F` | Aave V3 (Sparklend) | `withdraw(USDS, amount, subvault)` |
| 6 | sparklend:USDT | Sparklend Pool = `0xC13e21B648A5Ee794902342038FF3aDAB66BE987` | USDT | `0xdAC17F958D2ee523a2206206994597C13D831ec7` | Aave V3 (Sparklend) | `withdraw(USDT, amount, subvault)` |
| 7 | fluid-lend:USDC | fUSDC = `0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33` | USDC | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |
| 8 | fluid-lend:USDT | fUSDT = `0xADc234a4e90E2045f353F5d4fCdE66144d23b458` | USDT | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |
| 9 | aave-v3:USDC | Aave V3 Pool = `0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2` | USDC | (same) | Aave V3 | `withdraw(USDC, amount, subvault)` |
| 10 | compound-v3:USDC | cUSDCv3 = `0xc3d688B66703497DAA19211EEdff47f25384cdc3` | USDC | (same) | Compound V3 | `withdrawTo(subvault, USDC, amount)` |
| 11 | compound-v3:USDT | cUSDTv3 = `0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840` | USDT | (same) | Compound V3 | `withdrawTo(subvault, USDT, amount)` |
| 12 | morpho-steakhouse:USDC | steakUSDC = `0xBeEf01735C132Ada46AA9aA4c54623cAA92A64CB` | USDC | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |
| 13 | morpho-steakhouse:USDT | steakUSDT = `0xbEef047a543E45807105E51A8BBEFCc5950fcfBa` | USDT | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |
| 14 | morpho-gauntlet:USDC | gtUSDC = `0xdd0F28e19C1780eB6396170735D45153D261490d` | USDC | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |
| 15 | morpho-gauntlet-core | gtUSDCcore = `0x8eB67A509616cd6A7c1B3c8C21D48FF57df3d458` | USDC | (same) | ERC4626 | `redeem(shares, subvault, subvault)` |

## Mellow primeETH++ (used as the test Subvault)

| Field | Value |
|---|---|
| Vault | `0xd41f177Ec448476d287635CD3AE21457F94c2307` |
| Subvault 0 (used) | `0x36DC14Eb359132380806867C584e9F03BE43d03D` |
| Subvault 0 Verifier | `0xaba55f1026b59997cDefE53B5c3f6fB9926C75B2` |
| Vault DEFAULT_ADMIN_ROLE holder | `0x0Fb1fe5b41cBA3c01BBF48f73bC82b19f32b3053` |
| Oracle SUBMIT_REPORTS_ROLE holder | `0x6d64e42925c5338705563E8F598d711dB48B79D6` |

For tests that don't need the user-deposit-via-queue flow, deal the asset
directly to the Subvault (`deal(asset, SUBVAULT, amount)`). The Subvault is
just an address that holds funds and can be driven via `Subvault.call` once
the Safe has CALLER_ROLE in the vault and the Verifier has the call whitelisted.

## Architecture

```
src/
├── base/
│   ├── BaseWithdrawalModule.sol       — abstract: Safe + Verifier + execTransactionFromModule wiring
│   └── Erc4626WithdrawalModule.sol    — concrete: ERC4626.redeem(shares, subvault, subvault)
├── interfaces/
│   ├── IAaveV3Pool.sol
│   ├── IComet.sol
│   ├── IERC4626Min.sol
│   └── IMellowSubvault.sol            — Subvault.call + Verifier whitelist
├── aave-v3/
│   └── AaveV3WithdrawalModule.sol     — concrete: Pool.withdraw(asset, amount, subvault)
├── sparklend/
│   └── SparklendWithdrawalModule.sol  — extends AaveV3WithdrawalModule (same ABI)
├── compound-v3/
│   └── CompoundV3WithdrawalModule.sol — concrete: Comet.withdrawTo(subvault, asset, amount)
├── sky/
│   ├── SkySavingsUsdsWithdrawalModule.sol — extends Erc4626 (sUSDS)
│   └── SkyDsrWithdrawalModule.sol         — extends Erc4626 (sDAI)
├── spark/
│   └── SparkSavingsWithdrawalModule.sol   — extends Erc4626 (sUSDC)
├── fluid/
│   └── FluidLendWithdrawalModule.sol      — extends Erc4626 (fUSDC, fUSDT)
└── morpho/
    └── MorphoVaultWithdrawalModule.sol    — extends Erc4626 (steak/gauntlet vaults)

test/
├── BaseFork.t.sol                — shared fork + Safe + Subvault role setup
├── aave-v3/AaveV3.t.sol          — aave-v3:USDC fork test
├── sparklend/Sparklend.t.sol     — sparklend:USDS, sparklend:USDT, spark-savings:USDT
├── compound-v3/CompoundV3.t.sol  — cUSDCv3, cUSDTv3
├── sky/Sky.t.sol                 — sky-savings:USDS, sky-dsr:DAI
├── spark/SparkSavings.t.sol      — spark-savings:USDC
├── fluid/FluidLend.t.sol         — fluid-lend:USDC, fluid-lend:USDT
└── morpho/MorphoVault.t.sol      — steak/gauntlet vaults
```

## Build / test loop

```bash
export MAINNET_RPC_URL=https://mainnet.infura.io/v3/<your-infura-id>
forge build
forge test --mt test_FullFlow_Aave -vvvvv > test_FullFlow_Aave.out
# inspect each .out file for real protocol log emission
```

## Status checklist

### Source code
- [x] Base abstract module (BaseWithdrawalModule.sol)
- [x] Concrete ERC4626 module (Erc4626WithdrawalModule.sol)
- [x] Aave V3 module (refactored to extend Base)
- [x] Sparklend wrapper
- [x] Compound V3 module
- [x] Sky Savings USDS wrapper
- [x] Sky DSR (sDAI) wrapper
- [x] Spark Savings (sUSDC) wrapper
- [x] Fluid Lend (fUSDC, fUSDT) wrapper
- [x] Morpho Vault (steak/gauntlet) wrapper
- [x] Interfaces (IAaveV3Pool, IComet, IERC4626Min, IMellowSubvault)

### Tests
- [x] Existing AaveV3 test (uses primeETH++ vault/Subvault, WETH path) — needs import path fix
- [ ] BaseFork.t.sol shared scaffolding
- [ ] Aave V3 USDC test (deal-to-Subvault variant — primeETH++ vault doesn't accept USDC deposits via queue)
- [ ] Sparklend USDS/USDT tests
- [ ] Compound V3 USDC/USDT tests
- [ ] Sky Savings USDS / Sky DSR tests
- [ ] Spark Savings USDC test
- [ ] Fluid Lend USDC/USDT tests
- [ ] Morpho Steakhouse/Gauntlet tests

### Documentation
- [x] IMPLEMENTATION_PLAN.md (this file)
- [ ] Update ADR.md with multi-protocol implementations
- [ ] Update README.md with module catalog

## Key design decisions

1. **Single Safe + Subvault per test.** All routes can share one Subvault since the Verifier only checks (caller, target, selector). Different protocols mean different `target` so the whitelist entries don't collide.

2. **No user-deposit-via-Mellow-queue ceremony for the new tests.** Reason: primeETH++ vault is ETH-only; supporting USDC/USDT/USDS/DAI deposits would require either finding 4+ different Mellow vaults (expensive to discover and configure) or deploying a fresh Mellow stack (huge yak shave). Instead, `deal(asset, SUBVAULT, amount)` directly seeds the Subvault. The existing AaveV3 test keeps the full deposit flow as the "reference" e2e path. New tests focus on supply + module-withdraw.

3. **`amount` semantics**:
   - Aave V3 / Sparklend: underlying. `type(uint256).max` → "all".
   - Compound V3: underlying. `type(uint256).max` → Comet interprets as full base balance.
   - ERC4626 (Sky/Spark/Fluid/Morpho): SHARES (not underlying). `type(uint256).max` → balance of subvault.

4. **Withdrawn amount = balanceOf(asset, subvault) delta**. Ground truth across all protocols, including Compound V3 which has no return value.

5. **ONCHAIN_COMPACT verification only.** For each route, whitelist the curator-target-selector triple plus, where needed, the asset.approve selector for the supply leg.

## Compilation gotchas

- Existing `test/AaveV3WithdrawalModule.t.sol` imports `../src/AaveV3WithdrawalModule.sol` which moved to `../src/aave-v3/AaveV3WithdrawalModule.sol`. Need to update.
- Old module exposed `withdrawFromAave(uint256)` and `aaveWithdrawSelector()`. New API: `withdraw(uint256)` / `withdrawAll()` / `innerSelector()`. Test must be updated accordingly.
- Old test references `module.pool()` — keep this view in the new module by exposing `pool() = target`. (Done.)
- Mellow's `scripts/common/protocols/{Aave,Spark,ERC4626,Morpho,Fluid}Library.sol` use `MERKLE` (BitmaskVerifier) for flexibility on amounts. Our modules use `ONCHAIN_COMPACT` because the module pins all args, so we don't need argument-level verifier checks.

## Open items

- Decide: should the spark-savings:USDT route use `SparkSavingsWithdrawalModule` (incorrect — ERC4626 won't work because spUSDT is an AToken) or `SparklendWithdrawalModule` (correct). → Documented in `SparkSavingsWithdrawalModule` comments to use Sparklend.
- Aave V3 USDC test: primeETH++ uses ETH not USDC, so the test will deal USDC directly to Subvault.
