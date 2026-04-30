# defi-withdrawal-safe-modules

Custom Safe v1.5.0 module that lets any single owner of a 2-of-2 Safe trigger an
emergency withdrawal from Aave V3, executed through a Mellow Subvault. Deposits
into Aave (supply / approve / config) still require the full 2-of-2 threshold.

This is a concrete instance of the architecture in
[../P2P-Edge-cosigning-OPUS-6.md](../P2P-Edge-cosigning-OPUS-6.md): a tiny
per-protocol withdrawal module rather than a Roles Modifier policy.

## What is here

```
src/
  AaveV3WithdrawalModule.sol         the module — ~140 LOC, immutable, no admin
  interfaces/IAaveV3Pool.sol
  interfaces/IMellowSubvault.sol     IMellowSubvault + IMellowVerifier (subset)

test/
  AaveV3WithdrawalModule.t.sol       end-to-end fork test against the live
                                     primeETH++ Mellow vault on mainnet
lib/
  forge-std
  openzeppelin-contracts             v5.4.0
  safe-contracts -> ../../../safe/safe-smart-account-v1.5.0   (symlink)
```

The Safe v1.5.0 contracts are pulled in via remapping from a sibling repo so the
test can compile a real Safe singleton + SafeProxyFactory locally and use the
mainnet-deployed singleton at `0x41675C099F32341bf84BFc5382aF534df5C7461a` as
delegatecall target.

## Module design

`AaveV3WithdrawalModule` is bound at construction to one Safe, one Subvault, one
Aave V3 Pool, and one underlying asset. It exposes a single mutable function:

```solidity
function withdrawFromAave(uint256 amount) external returns (uint256 withdrawnAmount);
```

The function:

1. Reverts unless `msg.sender` is a current Safe owner (read live from the Safe).
2. Builds the Aave call exactly: `pool.withdraw(asset, amount, subvault)` —
   the receiver is hardcoded to the Subvault. The Safe cannot drain to itself.
3. Sanity-checks that the Mellow Verifier whitelists `(safe, pool, withdraw.selector)`
   under ONCHAIN_COMPACT.
4. Wraps the call in `Subvault.call(pool, 0, innerData, ONCHAIN_COMPACT_payload)`.
5. Calls `Safe.execTransactionFromModule(subvault, 0, outerData, Operation.Call)` —
   bypasses the 2-of-2 threshold but only for this one call shape.
6. Decodes Aave's returned `uint256` and emits `AaveWithdrawalExecuted`.

Hardcoded invariants the module **cannot** violate:

| property | value |
|---|---|
| operation | `Call` (no `DelegateCall`) |
| value     | `0` |
| target    | the bound Subvault |
| selector  | the bound Aave `withdraw(asset,amount,to)` |
| receiver  | the bound Subvault (preserves Mellow accounting) |
| any other call | impossible — there is no other entrypoint |

The Safe management surface (owners, threshold, modules, guards, fallback handler)
is untouched and remains under 2-of-2 control.

## Running the tests

The tests fork mainnet against a recent block. By default they use a public RPC.
For more reliable runs set your own:

```bash
export MAINNET_RPC_URL=https://your-archive-rpc
forge test -vv
```

If your RPC is not archive, edit `FORK_BLOCK` in
`test/AaveV3WithdrawalModule.t.sol` to a block within the RPC's state retention
window (publicnode keeps roughly the last ~128 blocks of state).

## What `test_FullFlow_DepositSupplyWithdraw` actually does

Walks through the production scenario, all on a real mainnet fork with no
contract or call mocks of any kind:

1. Forks Ethereum mainnet at a fixed recent block.
2. Deploys a 2-of-2 Safe v1.5.0 with `P2P` + `Edge` as owners (`SafeProxyFactory`
   created locally; proxy delegatecalls the existing mainnet singleton).
3. Deploys `AaveV3WithdrawalModule` for `(Safe, Subvault, AAVE V3 Pool, WETH)`.
4. Pranks the live Vault admin to grant the Safe `CALLER_ROLE` and `ALLOW_CALL_ROLE`
   on the Mellow Verifier.
5. 2-of-2 Safe tx: enables `AaveV3WithdrawalModule`.
6. 2-of-2 Safe tx: registers four ONCHAIN_COMPACT calls in the Verifier:
   `(Safe, WETH9, deposit)`, `(Safe, WETH, approve)`, `(Safe, Pool, supply)`,
   `(Safe, Pool, withdraw)`.
7. A regular user deposits 10 ETH into the live deposit queue.
8. Time skips past `depositInterval` and `oracle.timeout`. The (live) oracle role
   submits a same-price report; the deposit settles, the user receives shares,
   and the vault auto-pushes the 10 ETH to the (ETH-allowed) subvault via the
   `RedirectingDepositHook`.
9. **Edge submits, P2P approveHash** — `Subvault.call` to wrap subvault ETH into
   WETH (`WETH9.deposit{value: 10e18}()`).
10. **Edge submits, P2P approveHash** — `Subvault.call` to `WETH.approve(Pool, max)`.
11. **Edge submits, P2P approveHash** — `Subvault.call` to
    `Pool.supply(WETH, amount, subvault, 0)`. Subvault now holds aWETH.
12. **P2P alone (1-of-2)** calls `module.withdrawFromAave(type(uint256).max)`.
    WETH lands back in the Subvault. Edge does not sign anything in this step.

Asserts at each phase verify state changes (subvault ETH/WETH/aWETH balances,
Aave reserves) directly against the on-chain contracts.

The negative tests (`test_RevertWhen_*`) exercise the module's three failure
modes — non-owner caller, missing verifier whitelist, zero amount.

## Sample run

```
[PASS] test_FullFlow_DepositSupplyWithdraw() (gas: 1705214)
Logs:
  User shares minted: 9995743432903009480
  Subvault ETH balance after deposit: 10101000000000000000
  Subvault WETH balance after wrap: 10000000000000000000
  Subvault aWETH balance after supply: 9999999999999999999
  Subvault WETH balance after module withdrawal: 9999999999999999999
  Subvault aWETH balance after module withdrawal: 0

[PASS] test_ImmutablesWiredCorrectly() (gas: 11202)
[PASS] test_RevertWhen_NonOwnerCallsModule() (gas: 435939)
[PASS] test_RevertWhen_VerifierDoesNotWhitelistWithdraw() (gas: 222424)
[PASS] test_RevertWhen_ZeroAmount() (gas: 432022)
Suite result: ok. 5 passed; 0 failed; 0 skipped
```
