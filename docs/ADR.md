# ADR-0001: Per-Protocol Custom Withdrawal Modules over a Single Roles Modifier

**Status**: Accepted
**Date**: 2026-04-30
**Deciders**: P2P + Edge engineering
**Scope**: The Safe-driven 1-of-2 emergency-withdrawal authority for the joint
  curator Safe of the Mellow / UltraYield vault stack. Deposits, approvals,
  configuration, and new-venue onboarding remain on the 2-of-2 path and are out
  of scope for this ADR.

---

## Context

The joint curator (P2P.org + Edge Capital) needs an asymmetric authorization
model for the Mellow Subvault and UltraYield `fundsHolder` it controls:

- **Deposits / supplies / approvals / configuration** must require both
  organizations (`2-of-2`) — these are capital-deployment risk decisions.
- **Withdrawals / redeems / unwinds** must be executable by either organization
  alone (`1-of-2`) — risk-reduction must not be blocked by the other party,
  including during incident response.

Mellow's `Verifier` cannot distinguish whether a `Subvault.call` came from a
2-of-2-signed `execTransaction` or from a module path — it sees the curator
address as `who` in both cases. The asymmetry must therefore be enforced at
the Safe layer. The two industry-standard mechanisms for this on Safe v1.5+
are:

1. **Zodiac Roles Modifier v2** — one module, central permissions policy data
   structure, module rewrites the threshold to 1 for whitelisted call shapes.
2. **Per-protocol custom Safe modules** — many tiny modules, each enabled on
   the Safe, each hardcoded to one protocol/market/asset/recipient.

Karpatkey, ENS Endowment, and Lagoon Finance are the canonical Roles users
($1.5B+ AUM combined). Their precedent leans us toward Roles. A direct
comparison on this specific use case shows the tradeoff is closer than that
precedent suggests.

### The concrete comparison that drove this decision

For a single Aave V3 withdrawal:

```solidity
// Custom module — ~38 LOC, immutable, no admin, single function:
function withdrawFromAave(uint256 amount) external {
    if (msg.sender != safeOwner) revert NotSafeOwner();
    bytes memory data = abi.encodeCall(IAaveV3Pool.withdraw, (asset, amount, subvault));
    safe.execTransactionFromModule(pool, 0, data, Operation.Call);
}
```

vs. the equivalent Roles policy row (≈9 fields including byte offsets for the
struct decode of `marketParams`).

**For the UltraYield direct path, both are roughly equivalent in audit cost.**

For a Mellow `Subvault.call(where, value, data, payload)` withdrawal:

- **Custom module**: 45 LOC, reads as straight-line Solidity, the inner
  `data` is constructed by the compiler.
- **Roles policy**: byte-offset constraints on the inner `data` bytes
  parameter. Manual reasoning about ABI offsets across nested encodings.
  Real audit findings exist where a Roles offset was miscalculated by 32
  bytes and a "constrained" parameter was effectively unconstrained.

For the Mellow path, **the custom-module form is materially easier to audit
and harder to misconfigure**. The DSL footgun on nested calldata is the
deciding factor.

### Why "50 modules = 50 audits" is the wrong frame

With a single audited base contract per protocol family and instances generated
from a config table, the audit footprint at scale is:

| | Audit unit |
|---|---|
| `WithdrawModuleBase` | 1 audit, ~200 LOC |
| `AaveExitModule` template | 1 audit |
| `MorphoBlueExitModule` template | 1 audit |
| `ERC4626ExitModule` template | 1 audit |
| `MellowSubvaultExitWrapper` template | 1 audit |
| Per-deployment instance | scriptable verification, not full audit |

Compare to Roles: one audit of the Roles Modifier itself (already done by
Gnosis Guild) plus one big audit of the policy file plus one incremental
audit per policy update. **For a stable-venue curator, custom modules have
lower ongoing audit cost** because the policy file changes more often than
the module set does.

### Where Roles Modifier still has the edge

| Property | Winner |
|---|---|
| Onboarding velocity for a new venue | Roles (config change vs. code+audit+deploy) |
| Centralized policy diff review | Roles (one file vs. N contracts) |
| Tooling ecosystem (defi-kit, subgraph) | Roles |
| Per-instance audit clarity | Custom modules |
| Misconfiguration surface (calldata DSL) | Custom modules |
| Trust assumption volume | Custom modules (no DSL trust) |
| Determinism of emergency calldata | Custom modules (the module IS the calldata) |
| Per-venue revocation | Custom modules (`disableModule`) |
| Mellow nested `Subvault.call` ergonomics | Custom modules |

The Roles wins are operational ergonomics. The custom-module wins are
security-relevant.

---

## Decision

> **Use per-protocol custom Safe modules as the default authority for
> emergency withdrawals. Each module is bound at construction to one
> `(Safe, Subvault, protocol, asset)` tuple, has one entry function, no admin,
> no upgrade path, and a hardcoded receiver that preserves vault accounting.**

The first instance of this pattern in this repository is
[`AaveV3WithdrawalModule`](../src/AaveV3WithdrawalModule.sol).

### What this means in practice

For every production withdrawal path covered by an audited custom module:

1. Each module is one of `AaveExitModule`, `MorphoBlueExitModule`,
   `ERC4626ExitModule`, `MellowSubvaultExitWrapper`, etc., generated from a
   small set of audited base templates. The instance hardcodes target
   addresses, market IDs, asset, and receiver.
2. The module is enabled directly on the joint Safe via 2-of-2.
3. Authorized callers are the current Safe owners, read live from
   `IOwnerManager.isOwner()` so owner rotations are picked up automatically.
4. The module's only on-chain capability is the one hardcoded entrypoint —
   no DelegateCall, `value == 0`, target = bound Subvault, inner selector and
   inner receiver hardcoded.
5. The corresponding Mellow Verifier ONCHAIN_COMPACT entry
   (`(Safe, Pool, withdraw.selector)`) is added in the same 2-of-2 transaction
   that enables the module.
6. The Safe management surface (owners, threshold, modules, guards, fallback
   handler) is untouched and remains under 2-of-2 control.

### What this does NOT mean

Roles Modifier is **not banned**. It remains a defensible choice for:

- The long tail of low-stakes, high-churn integrations where audit cost per
  custom module is not justified.
- Venues whose withdrawal ABI is trivial (`withdraw(asset, amount, recipient)`)
  and whose receiver semantics are unambiguous (UltraYield-style direct
  positions, not Mellow nested ones).
- Bridging coverage gaps before a custom module exists.

When it is used, a Roles policy MUST satisfy the standard hardening invariants
(see "Mandatory invariants" below) and is treated as production code with
external review on every change. If a policy is added for a venue, the
matching custom module — once deployed and audited — replaces the Roles
permission for that venue. Duplicate authority is not allowed.

### Mandatory invariants for any withdrawal authority (custom module or Roles row)

| Invariant | Value |
|---|---|
| operation | `Call` only — never `DelegateCall` |
| value     | `0` — unless a specific protocol's withdrawal genuinely requires native ETH |
| target    | Whitelisted protocol contract or the bound Subvault |
| selector  | One of `withdraw` / `redeem` / `unwind` / `claim` |
| receiver / `to` / `owner` / `onBehalf` | Equals the address that preserves vault accounting (Safe for UltraYield where Safe is `fundsHolder`; Subvault for Mellow paths) |
| MultiSend | Disabled |
| ERC20 `transfer` / `approve` / `permit` | Forbidden |
| ERC721 / ERC1155 approvals | Forbidden |
| Safe management calls | Forbidden |

### Caller authorization (custom module specifics)

- A Safe owner allowlist, read live from the Safe so owner rotations propagate
  automatically.
- For Phase 4c (per the parent architecture): the same module may additionally
  authorize a Hypernative-controlled detector address. Granted via a separate
  2-of-2 transaction, revocable unilaterally by either P2P or Edge.

### Anti-sprawl rule

Avoid 50 independently-enabled Safe modules of disparate provenance. Either:

1. Use one custom module per high-TVL venue, generated from a small set of
   audited base templates with shared `WithdrawModuleBase` (preferred — what
   this repo implements); OR
2. If module count grows, migrate to a single audited `EmergencyExitRouter`
   module that staticcalls per-protocol adapters for validation and then
   drives the Safe. Adapters in that pattern MUST NOT be independently enabled
   modules — the router is the only privileged Safe module.

---

## Consequences

### Positive

- **Audit clarity**: each instance is small, immutable, and reviewable as
  straight-line Solidity in well under one hour.
- **Misconfiguration footprint shrinks**: no calldata DSL, no byte-offset
  reasoning, no struct-encoding traps.
- **Mellow `Subvault.call` becomes tractable**: the nested-bytes argument is
  built by the Solidity compiler, not authored as Roles offsets.
- **Per-venue blast radius**: a bug in one module is `disableModule(addr)`
  away from being neutralized; it cannot cascade to other venues.
- **Deterministic emergency calldata**: the module IS the calldata; no need
  to maintain a separate runbook of pre-built calldata templates.
- **Owner-rotation safety**: live `isOwner()` read means rotating P2P or Edge
  signing wallets does not require a module redeploy or reconfiguration.

### Negative

- **Onboarding latency**: every new venue requires `develop → audit → deploy
  → enable on Safe (2-of-2)`. Acceptable for a curator that adds venues
  monthly, painful for one that adds them weekly. The expected cadence here
  is monthly at most.
- **More enabled modules on the Safe**. `getModules()` returns a longer list.
  Mitigated by:
  - Standardized event schema across all modules (one indexable schema).
  - Standardized base contract so reviewers learn one pattern.
  - The future `EmergencyExitRouter` migration (anti-sprawl rule, option 2)
    if total enabled module count grows past ~10.
- **No central policy diff**. Reviewing the full curator authority surface
  means reading N module deployment configs rather than one policy file.
  Mitigated by a single `modules.json` deployment manifest enumerating
  every enabled module's `(target, selector, receiver, callers)`.

### Neutral / requires discipline

- Each new module is a privileged Safe-bypass path. The same suspicion that
  applies to enabling Roles applies to enabling a custom module — and applies
  N times here. The ~30-minute per-instance audit must actually happen.
- Templates must be locked (non-upgradeable, no admin). If upgradeability is
  ever introduced, the upgrade path becomes the dominant audit risk.
- Verifier ONCHAIN_COMPACT entries and module deployments are coupled.
  Adding a module without the matching Verifier entry produces a clean
  pre-flight revert (`WithdrawalNotAllowedByVerifier`), not silent failure.

---

## Alternatives Considered

### Alternative A — Zodiac Roles Modifier as the sole authority layer

**Why considered**: Karpatkey/ENS/Lagoon precedent. Mature tooling
(`defi-kit`, Roles Toolkit, subgraph). Policy as a single diffable artifact.

**Why rejected as default**: For Mellow's nested `Subvault.call`, the policy
DSL requires byte-offset constraints on the inner `data` parameter — a known
class of audit findings. The misconfiguration surface for the path-set this
curator actually operates on is materially larger than for the same paths
expressed as compiled Solidity in a per-protocol module.

**Status**: Retained as a fallback for the long tail of low-stakes venues
and as a coverage bridge before a custom module exists.

### Alternative B — Many nested Safes

**Why considered**: Threshold nesting is a common multisig pattern.

**Why rejected**: Threshold nesting alone does not give function-level
deposit-vs-withdrawal separation; it still requires a module/guard/router to
decide which functions each nested Safe may execute. It also multiplies
queues, signers, recovery paths, and incident-response complexity. Useful
only at a different layer (each Safe owner can be a per-organization internal
Safe/MPC quorum), not as the joint vault structure.

### Alternative C — MPC custody / policy engine (Fireblocks, Fordefi, Turnkey, BitGo) as the authority layer

**Why considered**: Mature off-chain policy engines, hot/warm/cold MPC
quorums, ABI-aware rules. Edge Capital already runs Fireblocks + Fordefi at
~300 daily DeFi tx.

**Why rejected as authority layer**: Mellow's Verifier and UltraYield's
`fundsHolder` see a single on-chain address. An MPC policy is off-chain and
vendor-controlled. A misconfigured Fireblocks workspace becomes a single
point of trust with zero on-chain check.

**Status**: Retained at the *signer layer below* the Safe. Each Safe owner
address is itself an MPC quorum. This is what Edge already runs in
production.

### Alternative D — All-Mellow `CUSTOM_VERIFIER`

**Why considered**: A single Solidity contract on the Mellow side could
encode arbitrary parameter constraints.

**Why rejected**: Mellow's Verifier sees `who = Safe` regardless of whether
the call came from `execTransaction` (2-of-2) or `execTransactionFromModule`
(1-of-anything). The asymmetry cannot be enforced at the Verifier — it
must live at the Safe layer.

**Status**: Useful as a *complement* (defense-in-depth restriction on
per-call arguments), not as the asymmetric-threshold mechanism.

### Alternative E — Single `EmergencyExitRouter` module with per-protocol adapters

**Why considered**: Avoids module sprawl while keeping per-protocol custom
code.

**Why deferred**: Equivalent security properties for our current 1–5 venue
deployment, with extra glue code. Defer to the migration triggered by the
anti-sprawl rule (option 2 above) once enabled-module count grows past ~10.

---

## Implementation reference

The repository now ships modules for the full P2P Low-Risk Blue-Chip Rebalancer
universe (15 routes, 6 protocols). All concrete modules extend a single audit
target — [`src/base/BaseWithdrawalModule.sol`](../src/base/BaseWithdrawalModule.sol)
— which encapsulates the Safe + Mellow Verifier + `Subvault.call` wiring. Three
concrete shapes derive from it; per-protocol named subclasses are thin wrappers
for audit / runbook clarity.

```
src/
├── base/
│   ├── BaseWithdrawalModule.sol       — abstract: Safe + Verifier + execTransactionFromModule wiring
│   └── Erc4626WithdrawalModule.sol    — concrete: ERC4626.redeem(shares, subvault, subvault)
├── aave-v3/
│   └── AaveV3WithdrawalModule.sol     — concrete: Pool.withdraw(asset, amount, subvault)
├── sparklend/
│   └── SparklendWithdrawalModule.sol  — extends AaveV3WithdrawalModule (Aave V3 ABI fork)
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
```

### Route → module mapping (verified mainnet addresses)

| Rebalancer route | Vault / Pool address | Module |
|---|---|---|
| sky-savings:USDS | sUSDS = `0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD` | `SkySavingsUsdsWithdrawalModule` |
| sky-dsr:DAI | sDAI = `0x83F20F44975D03b1b09e64809B757c47f942BEeA` | `SkyDsrWithdrawalModule` |
| spark-savings:USDC | sUSDC = `0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE` | `SparkSavingsWithdrawalModule` |
| spark-savings:USDT | spUSDT (Sparklend AToken) = `0xe7dF13b8e3d6740fe17CBE928C7334243d86c92f` | `SparklendWithdrawalModule` (asset = USDT) |
| sparklend:USDS | Sparklend Pool = `0xC13e21B648A5Ee794902342038FF3aDAB66BE987` | `SparklendWithdrawalModule` (asset = USDS) |
| sparklend:USDT | Sparklend Pool = `0xC13e21B648A5Ee794902342038FF3aDAB66BE987` | `SparklendWithdrawalModule` (asset = USDT) |
| fluid-lend:USDC | fUSDC = `0x9Fb7b4477576Fe5B32be4C1843aFB1e55F251B33` | `FluidLendWithdrawalModule` |
| fluid-lend:USDT | fUSDT = `0x5C20B550819128074FD538Edf79791733ccEdd18` | `FluidLendWithdrawalModule` |
| aave-v3:USDC | Aave V3 Pool = `0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2` | `AaveV3WithdrawalModule` |
| compound-v3:USDC | cUSDCv3 = `0xc3d688B66703497DAA19211EEdff47f25384cdc3` | `CompoundV3WithdrawalModule` |
| compound-v3:USDT | cUSDTv3 = `0x3Afdc9BCA9213A35503b077a6072F3D0d5AB0840` | `CompoundV3WithdrawalModule` |
| morpho-steakhouse:USDC | steakUSDC = `0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB` | `MorphoVaultWithdrawalModule` |
| morpho-steakhouse:USDT | steakUSDT = `0xbEef047a543E45807105E51A8BBEFCc5950fcfBa` | `MorphoVaultWithdrawalModule` |
| morpho-gauntlet:USDC | gtUSDC = `0xdd0f28e19C1780eb6396170735D45153D261490d` | `MorphoVaultWithdrawalModule` |
| morpho-gauntlet-core | gtUSDCcore = `0x8eB67A509616cd6A7c1B3c8C21D48FF57df3d458` | `MorphoVaultWithdrawalModule` |

### Three call shapes used

| Shape | Inner call | Used by |
|---|---|---|
| Aave V3 / Sparklend | `Pool.withdraw(asset, amount, subvault)` returning `uint256` | Aave V3 USDC, Sparklend USDS / USDT, Spark Savings USDT |
| Compound V3 Comet | `Comet.withdrawTo(subvault, asset, amount)` no return | cUSDCv3, cUSDTv3 |
| ERC-4626 redeem | `vault.redeem(shares, subvault, subvault)` returning `uint256 assets` (shares = `balanceOf(subvault)` for max) | Sky / Spark Savings / Fluid / Morpho |

The Compound V3 path uses `withdrawTo(...)` (not `withdraw(...)`) so the
recipient is pinned in calldata. All ERC-4626 modules pass the Subvault as
both `receiver` AND `owner` — the Subvault is the share holder and the
underlying-recipient.

### Per-route fork test status (block 25025000)

All 15 routes covered by 20 passing forge tests under `test/`. Each test:
- forks Ethereum mainnet at a fixed block,
- deploys a 2-of-2 Safe v1.5.0 with P2P + Edge as owners,
- grants the Safe `CALLER_ROLE` and `ALLOW_CALL_ROLE` on the live primeETH++ Mellow Subvault,
- whitelists the curator's call shapes in the Verifier under ONCHAIN_COMPACT,
- enables the route's withdrawal module on the Safe,
- (where the asset isn't ETH) deals the asset directly to the Subvault,
- runs the curator path (Edge submits, P2P approveHash) for `approve` + `supply` / `deposit`,
- runs P2P-only `module.withdraw(type(uint256).max)` and asserts on real `balanceOf` deltas.

No mocks are used. Real protocol events (`Mint`, `Burn`, `Supply`, `Withdraw`,
`Deposit`) are emitted into the trace and verified.

---

## References

- [P2P-Edge-cosigning-OPUS-6.md](../../P2P-Edge-cosigning-OPUS-6.md) — original
  reasoning that drove this decision (custom-modules-vs-Roles re-evaluation).
- [Safe v1.5.0 ModuleManager](https://github.com/safe-global/safe-smart-account/blob/v1.5.0/contracts/base/ModuleManager.sol).
- [Mellow Verifier](https://github.com/mellow-finance/flexible-vaults/blob/main/src/permissions/Verifier.sol).
- [Zodiac Roles Modifier v2](https://docs.roles.gnosisguild.org/) — the
  alternative kept as a fallback for the long tail.
