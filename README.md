# defi-withdrawal-safe-modules

Custom Safe v1.5.0 modules that let any single owner of a 2-of-2 Safe trigger
an emergency withdrawal from a yield protocol back into a Mellow Subvault.
Deposits, approvals, and configuration still require the full 2-of-2 threshold.

The repository covers the full
[P2P Low-Risk Blue-Chip Rebalancer](../P2P-Low-Risk-Blue-Chip-Rebalancer/)
universe — 15 routes across 6 protocols.

The architecture decision (per-protocol custom Safe modules over Zodiac Roles)
is recorded in [docs/ADR.md](docs/ADR.md). The implementation map and route
table live in [docs/IMPLEMENTATION_PLAN.md](docs/IMPLEMENTATION_PLAN.md).

## Module catalog

```
src/
├── base/
│   ├── BaseWithdrawalModule.sol            (abstract)
│   └── Erc4626WithdrawalModule.sol         (concrete — used by 5 protocols)
├── interfaces/
│   ├── IAaveV3Pool.sol
│   ├── IComet.sol
│   ├── IERC4626Min.sol
│   └── IMellowSubvault.sol                 (Subvault.call + Verifier whitelist)
├── aave-v3/
│   └── AaveV3WithdrawalModule.sol          (aave-v3:USDC + WETH variant)
├── sparklend/
│   └── SparklendWithdrawalModule.sol       (sparklend:USDS, sparklend:USDT, spark-savings:USDT)
├── compound-v3/
│   └── CompoundV3WithdrawalModule.sol      (cUSDCv3, cUSDTv3)
├── sky/
│   ├── SkySavingsUsdsWithdrawalModule.sol  (sUSDS)
│   └── SkyDsrWithdrawalModule.sol          (sDAI)
├── spark/
│   └── SparkSavingsWithdrawalModule.sol    (sUSDC ERC-4626 vault)
├── fluid/
│   └── FluidLendWithdrawalModule.sol       (fUSDC, fUSDT)
└── morpho/
    └── MorphoVaultWithdrawalModule.sol     (Steakhouse + Gauntlet MetaMorpho vaults)
```

Three concrete shapes:

| Shape | Inner call (receiver pinned to Subvault) | Used by |
|---|---|---|
| Aave V3 / Sparklend | `Pool.withdraw(asset, amount, subvault)` | Aave V3, Sparklend, Spark Savings USDT |
| Compound V3 Comet | `Comet.withdrawTo(subvault, asset, amount)` | Compound V3 |
| ERC-4626 redeem | `vault.redeem(shares, subvault, subvault)` | Sky, Spark Savings USDC, Fluid, Morpho |

## Common module guarantees

Every module — regardless of protocol shape — enforces these on-chain invariants:

| | |
|---|---|
| operation | `Call` only (no `DelegateCall`) |
| value forwarded | `0` |
| target of `Subvault.call` | the bound `target` (pool / vault / Comet) |
| inner `receiver` / `to` | the bound Subvault — proceeds CANNOT be redirected |
| caller | a current Safe owner (live `isOwner()` read) |
| withdrawn amount measurement | `balanceOf(asset, subvault)` delta (ground truth) |
| Verifier preflight | `isAllowedCall(safe, target, innerData)` — fails fast if missing |

The Safe management surface (owners, threshold, modules, guards, fallback
handler) is untouched and remains under 2-of-2 control.

## Tests

Each route has a fork test against the live mainnet contract. The full suite
(20 tests, 15 routes) passes against Ethereum mainnet at fork block
25025000 with no mocks of any kind. Real protocol events (`Supply`,
`Withdraw`, `Deposit`, `Mint`, `Burn`, `Transfer`) are emitted into the trace.

```bash
export MAINNET_RPC_URL=https://mainnet.infura.io/v3/<your-infura-id>
forge test
```

To inspect a single route's full trace:

```bash
forge test --mt test_FullFlow_AaveV3Usdc -vvvvv > test_logs/AaveV3Usdc.txt
```

### Per-test scenarios

Each `test_FullFlow_*`:

1. Forks Ethereum mainnet at block 25025000.
2. Deploys a 2-of-2 Safe v1.5.0 (`P2P` + `Edge`) via a locally-instantiated
   `SafeProxyFactory` against the canonical mainnet singleton at
   `0x41675C099F32341bf84BFc5382aF534df5C7461a`.
3. Pranks the live primeETH++ Mellow Vault admin to grant the Safe
   `CALLER_ROLE` + `ALLOW_CALL_ROLE` on the Subvault Verifier.
4. 2-of-2 Safe tx whitelists the route's required call shapes
   (`asset.approve`, `protocol.supply` / `deposit`, `protocol.withdraw` /
   `redeem`) under ONCHAIN_COMPACT.
5. 2-of-2 Safe tx enables the per-route withdrawal module.
6. Either (a) routes user ETH through the Mellow deposit queue and oracle
   settlement (existing AaveV3 WETH e2e test) or (b) deals the underlying
   asset directly to the Subvault.
7. **Edge submits, P2P approveHash** — `Subvault.call` to approve the spender.
8. **Edge submits, P2P approveHash** — `Subvault.call` to supply / deposit.
9. **P2P alone (1-of-2)** — `module.withdraw(type(uint256).max)`.
10. Asserts on real `balanceOf` deltas, share burn, and aToken/cToken zero state.

## Layout

```
defi-withdrawal-safe-modules/
├── src/                  → modules + interfaces, organized per protocol
├── test/                 → fork tests, organized per protocol
├── docs/
│   ├── ADR.md            → architecture decision: custom modules over Roles
│   └── IMPLEMENTATION_PLAN.md
├── test_logs/            → -vvvvv inspection output, one file per protocol
├── foundry.toml
├── remappings.txt
└── lib/                  → forge-std, openzeppelin-contracts v5.4.0,
                              safe-smart-account v1.5.0 (git submodules)
```

## Sample run

```
Ran 8 test suites in 2.44s (19.45s CPU time):
  20 tests passed, 0 failed, 0 skipped (20 total tests)

[PASS] test_FullFlow_DepositSupplyWithdraw  (Aave V3 + Mellow ETH deposit queue)
[PASS] test_FullFlow_AaveV3Usdc
[PASS] test_FullFlow_SparklendUsds
[PASS] test_FullFlow_SparklendUsdt
[PASS] test_FullFlow_SparkSavingsUsdt_isSparklend
[PASS] test_FullFlow_CompoundV3Usdc
[PASS] test_FullFlow_CompoundV3Usdt
[PASS] test_FullFlow_SkySavingsUsds
[PASS] test_FullFlow_SkyDsrDai
[PASS] test_FullFlow_SparkSavingsUsdc
[PASS] test_FullFlow_FluidLendUsdc
[PASS] test_FullFlow_FluidLendUsdt
[PASS] test_FullFlow_SteakhouseUsdc
[PASS] test_FullFlow_SteakhouseUsdt
[PASS] test_FullFlow_GauntletUsdcPrime
[PASS] test_FullFlow_GauntletUsdcCore
+ 4 negative tests (zero-amount, non-owner, missing whitelist, immutables)
```
