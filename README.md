# FounderPrint

FounderPrint is a Stacks smart contract that builds verifiable, on-chain execution histories for project founders. It tracks milestone delivery, treasury stewardship, and community follow-through, aggregating all activity into a transparent reputation score that any protocol, DAO, or investor can query without trust assumptions.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Owner: Verifier Management](#owner-verifier-management)
  - [Project Management](#project-management)
  - [Milestone Management](#milestone-management)
  - [Treasury Stewardship](#treasury-stewardship)
  - [Community Follow-Through Voting](#community-follow-through-voting)
  - [Read-Only Queries](#read-only-queries)
- [Reputation Scoring](#reputation-scoring)
- [Status Codes](#status-codes)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

FounderPrint solves a trust problem in decentralized ecosystems: there is no canonical, tamper-resistant record of whether a founder actually delivered on their commitments. FounderPrint creates that record by combining three independent signals:

- **Milestone delivery** — authorized verifiers review and score submitted milestones (0-100).
- **Treasury stewardship** — inflows, outflows, and misuse flags are logged against each project.
- **Community follow-through** — any community member can rate a verified milestone, providing a crowd-sourced accountability layer.

All three signals feed into a single composite reputation score per founder principal that any on-chain or off-chain consumer can read at any time.

---

## Features

- Permissioned verifier network managed by the contract owner
- Auto-incrementing IDs for projects, milestones, and treasury events
- Full milestone lifecycle: pending, verified, rejected, disputed, and dispute resolution
- Dispute escalation path — founders can contest rejections; the owner resolves with a binding decision
- Immutable treasury event log with misuse flagging
- One-vote-per-address community rating on verified milestones, with self-vote prevention
- Per-founder reputation map updated atomically with every relevant action
- Lazy reputation initialization — a record is created on first interaction
- Composite scoring formula: 60% delivery + 40% community, range 0-100
- Milestone completion rate derived purely from on-chain counts
- All state accessible through read-only functions with no gas cost to callers

---

## Architecture

```
CONTRACT-OWNER
    |
    +-- add-verifier / remove-verifier
    |
    +-- admin-close-project
    |
    +-- resolve-dispute

VERIFIERS
    |
    +-- verify-milestone
    +-- reject-milestone
    +-- flag-treasury-event

FOUNDERS (any principal)
    |
    +-- register-project
    +-- close-project
    +-- submit-milestone
    +-- dispute-milestone
    +-- record-treasury-inflow / record-treasury-outflow

COMMUNITY (any principal except the milestone founder)
    |
    +-- cast-followthrough-vote
```

Data maps:

| Map | Key | Purpose |
|---|---|---|
| `verifiers` | `principal` | Tracks active/inactive verifiers |
| `projects` | `project-id` | Project metadata and live treasury balance |
| `founder-project-count` | `principal` | Total projects registered by a founder |
| `founder-projects` | `principal + index` | Paginated project index per founder |
| `milestones` | `milestone-id` | Full milestone record including scores and verifier notes |
| `treasury-events` | `event-id` | Append-only treasury event log |
| `community-votes` | `milestone-id + voter` | Individual community ratings |
| `vote-tallies` | `milestone-id` | Aggregate rating and count per milestone |
| `founder-reputation` | `principal` | Running reputation totals per founder |

---

## Error Codes

| Constant | Code | Meaning |
|---|---|---|
| `ERR-NOT-OWNER` | `u100` | Caller is not the contract owner |
| `ERR-NOT-FOUNDER` | `u101` | Caller is not the project founder |
| `ERR-NOT-VERIFIER` | `u102` | Caller is not an active verifier |
| `ERR-PROJECT-NOT-FOUND` | `u103` | No project exists with the given ID |
| `ERR-MILESTONE-NOT-FOUND` | `u104` | No milestone exists with the given ID |
| `ERR-ALREADY-EXISTS` | `u105` | Resource already registered |
| `ERR-INVALID-SCORE` | `u106` | Score exceeds the maximum of 100 |
| `ERR-INVALID-AMOUNT` | `u107` | Amount must be greater than zero |
| `ERR-ALREADY-VERIFIED` | `u108` | Milestone is no longer in pending status |
| `ERR-ALREADY-VOTED` | `u109` | Caller has already voted on this milestone |
| `ERR-PROJECT-CLOSED` | `u110` | Project is not active |
| `ERR-INVALID-STATUS` | `u111` | Transition not allowed from current status |
| `ERR-UNAUTHORIZED` | `u112` | General authorization failure |

---

## Contract Functions

### Owner: Verifier Management

#### `add-verifier`

```clarity
(add-verifier (addr principal)) -> (response bool uint)
```

Registers a new authorized verifier. Only the contract owner may call this function. Fails with `ERR-ALREADY-EXISTS` if the address is already registered (active or inactive).

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Stacks address to grant verifier status |

---

#### `remove-verifier`

```clarity
(remove-verifier (addr principal)) -> (response bool uint)
```

Deactivates an existing verifier by setting `active` to `false`. The record is retained for historical reference. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Stacks address to deactivate |

---

### Project Management

#### `register-project`

```clarity
(register-project (name (string-ascii 64)) (description (string-ascii 256))) -> (response uint uint)
```

Registers a new project under the calling principal. Initializes a reputation record for the founder if one does not already exist. Returns the new project ID.

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | Short project name |
| `description` | `string-ascii 256` | Project summary |

---

#### `close-project`

```clarity
(close-project (project-id uint) (new-status uint)) -> (response bool uint)
```

Allows the project founder to mark their project as completed (`u1`) or abandoned (`u2`). The project must currently be active. Closed projects reject new milestones and treasury events.

| Parameter | Type | Description |
|---|---|---|
| `project-id` | `uint` | ID of the project to close |
| `new-status` | `uint` | `u1` for completed, `u2` for abandoned |

---

#### `admin-close-project`

```clarity
(admin-close-project (project-id uint) (new-status uint)) -> (response bool uint)
```

Allows the contract owner to forcibly close any project, for example in response to confirmed fraud. Accepts the same status codes as `close-project`.

| Parameter | Type | Description |
|---|---|---|
| `project-id` | `uint` | ID of the project to close |
| `new-status` | `uint` | `u1` for completed, `u2` for abandoned |

---

### Milestone Management

#### `submit-milestone`

```clarity
(submit-milestone
  (project-id uint)
  (title (string-ascii 64))
  (description (string-ascii 256))
  (due-height uint)
) -> (response uint uint)
```

Submits a new milestone against an active project. The caller must be the project founder. Increments the founder's `total-milestones` counter and initializes an empty vote tally. Returns the new milestone ID.

| Parameter | Type | Description |
|---|---|---|
| `project-id` | `uint` | Project this milestone belongs to |
| `title` | `string-ascii 64` | Short milestone title |
| `description` | `string-ascii 256` | Detailed description of the deliverable |
| `due-height` | `uint` | Target Stacks block height for completion |

---

#### `verify-milestone`

```clarity
(verify-milestone
  (milestone-id uint)
  (delivery-score uint)
  (note (string-ascii 128))
) -> (response bool uint)
```

Marks a pending milestone as verified and records a delivery score (0-100). The caller must be an active verifier. Updates the founder's `verified-milestones` and `delivery-score-sum`.

| Parameter | Type | Description |
|---|---|---|
| `milestone-id` | `uint` | Milestone to verify |
| `delivery-score` | `uint` | Quality score 0-100 |
| `note` | `string-ascii 128` | Verifier's assessment note |

---

#### `reject-milestone`

```clarity
(reject-milestone (milestone-id uint) (note (string-ascii 128))) -> (response bool uint)
```

Marks a pending milestone as rejected. The caller must be an active verifier. Updates the founder's `rejected-milestones` counter.

| Parameter | Type | Description |
|---|---|---|
| `milestone-id` | `uint` | Milestone to reject |
| `note` | `string-ascii 128` | Reason for rejection |

---

#### `dispute-milestone`

```clarity
(dispute-milestone (milestone-id uint)) -> (response bool uint)
```

Allows the milestone's founder to escalate a rejected milestone to disputed status. Only valid when the milestone is in `STATUS-REJECTED`. The dispute must then be resolved by the contract owner.

| Parameter | Type | Description |
|---|---|---|
| `milestone-id` | `uint` | Rejected milestone to dispute |

---

#### `resolve-dispute`

```clarity
(resolve-dispute
  (milestone-id uint)
  (new-status uint)
  (delivery-score uint)
  (note (string-ascii 128))
) -> (response bool uint)
```

Resolves a disputed milestone. Only the contract owner may call this. The milestone must be in `STATUS-DISPUTED`. The owner provides a final status (verified or rejected), a delivery score, and a resolution note. Updates the founder's reputation accordingly.

| Parameter | Type | Description |
|---|---|---|
| `milestone-id` | `uint` | Disputed milestone to resolve |
| `new-status` | `uint` | `u1` for verified, `u2` for rejected |
| `delivery-score` | `uint` | Final delivery score 0-100 |
| `note` | `string-ascii 128` | Resolution note |

---

### Treasury Stewardship

#### `record-treasury-inflow`

```clarity
(record-treasury-inflow
  (project-id uint)
  (amount uint)
  (description (string-ascii 128))
) -> (response bool uint)
```

Logs a treasury inflow and increases the project's recorded `treasury-balance`. The caller must be the project founder or the contract owner. Amount must be greater than zero.

| Parameter | Type | Description |
|---|---|---|
| `project-id` | `uint` | Project receiving the funds |
| `amount` | `uint` | Amount received (in microSTX or token units) |
| `description` | `string-ascii 128` | Source or context of the inflow |

---

#### `record-treasury-outflow`

```clarity
(record-treasury-outflow
  (project-id uint)
  (amount uint)
  (description (string-ascii 128))
) -> (response bool uint)
```

Logs a treasury outflow and decreases the project's `treasury-balance`, flooring at zero. The caller must be the project founder or the contract owner. Amount must be greater than zero.

| Parameter | Type | Description |
|---|---|---|
| `project-id` | `uint` | Project spending the funds |
| `amount` | `uint` | Amount spent |
| `description` | `string-ascii 128` | Purpose of the expenditure |

---

#### `flag-treasury-event`

```clarity
(flag-treasury-event (event-id uint) (description (string-ascii 128))) -> (response uint uint)
```

Creates a new `misuse-flag` event in the treasury log linked to a prior event. The caller must be an active verifier or the contract owner. Increments the founder's `treasury-flags` counter. Returns the new flag event ID.

| Parameter | Type | Description |
|---|---|---|
| `event-id` | `uint` | ID of the treasury event being flagged |
| `description` | `string-ascii 128` | Description of the suspected misuse |

---

### Community Follow-Through Voting

#### `cast-followthrough-vote`

```clarity
(cast-followthrough-vote
  (milestone-id uint)
  (rating uint)
  (comment (string-ascii 128))
) -> (response bool uint)
```

Submits a community rating (0-100) for a verified milestone. Each address may vote once per milestone. The milestone's founder cannot vote on their own milestone. Updates the aggregate vote tally and the founder's `community-score-sum` and `community-vote-count`.

| Parameter | Type | Description |
|---|---|---|
| `milestone-id` | `uint` | Verified milestone to rate |
| `rating` | `uint` | Follow-through rating 0-100 |
| `comment` | `string-ascii 128` | Qualitative feedback |

---

### Read-Only Queries

All read-only functions are free to call and do not require a transaction.

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-project` | `project-id uint` | `(optional project)` | Full project record |
| `get-milestone` | `milestone-id uint` | `(optional milestone)` | Full milestone record |
| `get-treasury-event` | `event-id uint` | `(optional event)` | Single treasury event |
| `get-founder-reputation` | `founder principal` | `(optional reputation)` | Raw reputation map entry |
| `get-vote-tally` | `milestone-id uint` | `(optional tally)` | Total rating and vote count |
| `get-community-vote` | `milestone-id uint, voter principal` | `(optional vote)` | Individual vote record |
| `get-verifier-info` | `addr principal` | `(optional verifier)` | Verifier active status |
| `get-founder-project-count` | `founder principal` | `uint` | Number of projects registered |
| `get-founder-project-at` | `founder principal, index uint` | `(optional {project-id})` | Project ID at a given index |
| `get-project-nonce` | — | `uint` | Total projects ever registered |
| `get-milestone-nonce` | — | `uint` | Total milestones ever submitted |
| `get-treasury-event-nonce` | — | `uint` | Total treasury events ever recorded |
| `get-avg-delivery-score` | `founder principal` | `uint` | Average verifier score (0-100) |
| `get-avg-community-score` | `founder principal` | `uint` | Average community rating (0-100) |
| `get-composite-score` | `founder principal` | `uint` | Weighted composite (0-100) |
| `get-completion-rate` | `founder principal` | `uint` | Verified / total milestones as % |

---

## Reputation Scoring

**Average Delivery Score**

```
avg-delivery = delivery-score-sum / verified-milestones
```

Reflects the average quality score assigned by verifiers across all approved milestones.

**Average Community Score**

```
avg-community = community-score-sum / community-vote-count
```

Reflects the crowd-sourced follow-through perception across all community votes.

**Composite Score**

```
composite = ((avg-delivery * 60) + (avg-community * 40)) / 100
```

A single 0-100 number combining verifier and community signals. Weighted toward verifier judgement (60%) since verifiers are accountable and permissioned, while community signals (40%) add a broader participation layer.

**Completion Rate**

```
completion-rate = (verified-milestones * 100) / total-milestones
```

Expresses the percentage of submitted milestones that ultimately passed verification, including those resolved through the dispute process.

All scores return `u0` when the denominator is zero (no data yet).

---

## Status Codes

### Milestone Status

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-PENDING` | `u0` | Submitted, awaiting verifier action |
| `STATUS-VERIFIED` | `u1` | Approved by a verifier or via dispute resolution |
| `STATUS-REJECTED` | `u2` | Rejected by a verifier |
| `STATUS-DISPUTED` | `u3` | Founder has contested a rejection |

### Project Status

| Constant | Value | Meaning |
|---|---|---|
| `PROJECT-ACTIVE` | `u0` | Accepting milestones and treasury events |
| `PROJECT-COMPLETED` | `u1` | Closed as successfully delivered |
| `PROJECT-ABANDONED` | `u2` | Closed as abandoned |

---

## Installation

FounderPrint is developed and tested with [Clarinet](https://github.com/hirosystems/clarinet), Hiro's Clarity development toolchain.

**Prerequisites**

- [Clarinet](https://github.com/hirosystems/clarinet#installation) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for Vitest-based tests, optional)
- Git

**Clone the repository**

```bash
git clone https://github.com/your-org/founderprint.git
cd founderprint
```

**Initialize a Clarinet project (if starting fresh)**

```bash
clarinet new founderprint
cd founderprint
```

**Place the contract**

Copy `founderprint.clar` into the `contracts/` directory:

```bash
cp path/to/founderprint.clar contracts/founderprint.clar
```

**Register the contract in `Clarinet.toml`**

```toml
[contracts.founderprint]
path = "contracts/founderprint.clar"
clarity_version = 3
epoch = "3.0"
```

**Check the contract**

```bash
clarinet check
```

A clean output confirms the contract passes syntax and type checking.

---

## Running Tests

**Launch the Clarinet REPL**

```bash
clarinet console
```

Example REPL session:

```clarity
;; Register a project
(contract-call? .founderprint register-project "My Project" "Building something great")
;; => (ok u1)

;; Add a verifier (as CONTRACT-OWNER)
(contract-call? .founderprint add-verifier 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG)
;; => (ok true)

;; Submit a milestone
(contract-call? .founderprint submit-milestone u1 "MVP Launch" "Ship the initial product" u5000)
;; => (ok u1)

;; Query composite score
(contract-call? .founderprint get-composite-score tx-sender)
;; => u0  (no verified milestones yet)
```

**Run automated tests with Vitest**

If a test suite is provided:

```bash
npm install
npm test
```

Or using the Clarinet test runner directly:

```bash
clarinet test
```

---

## Deployment

### Testnet (Stacks Testnet)

1. Ensure you have a funded testnet wallet. Obtain STX from the [Stacks faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).

2. Configure your deployer account in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your testnet mnemonic here"
```

3. Deploy with Clarinet:

```bash
clarinet deployments apply --testnet
```

4. Confirm deployment on the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Ensure your deployer wallet holds sufficient STX to cover the deployment fee.

2. Configure `settings/Mainnet.toml` with your mainnet deployer mnemonic.

3. Generate a deployment plan:

```bash
clarinet deployments generate --mainnet
```

4. Review the generated plan in `deployments/` and apply:

```bash
clarinet deployments apply --mainnet
```

5. Record the deployed contract address. All subsequent `contract-call?` interactions reference this address.

**Post-deployment checklist**

- Call `add-verifier` for each trusted verifier address before any projects go live.
- Verify the contract is visible and readable on the [Stacks Explorer](https://explorer.hiro.so/).
- Optionally publish the contract source to enable automatic ABI discovery by wallets and indexers.

---

## Security Considerations

**Contract owner key management**
The `CONTRACT-OWNER` is set to `tx-sender` at deploy time and cannot be changed. Compromise of the deployer key allows admin-closing of any project, adding/removing verifiers, and resolving all disputes. Use a hardware wallet or multi-sig for the deployer account.

**Verifier trust**
Verifiers have significant power: they approve and reject milestones, and they can flag treasury events. Add verifiers only after careful vetting. The owner can deactivate any verifier at any time.

**Treasury balance is informational**
The `treasury-balance` field in each project is a ledger maintained by manual record calls. It does not hold actual STX or tokens. It can drift from reality if outflows exceed recorded inflows (the contract floors at zero rather than erroring). It should be treated as an indicative audit trail, not a custodial balance.

**Integer division truncation**
All average and composite score calculations use integer division. Scores are truncated, not rounded. This is consistent but means a small number of milestones can produce less precise averages.

**No upgrade path**
This contract has no upgrade mechanism. Any changes require redeployment to a new address. Plan data migration strategies before deploying to mainnet.

**Read-only nonce functions**
`get-project-nonce`, `get-milestone-nonce`, and `get-treasury-event-nonce` expose global counters that can be used to enumerate all records. This is intentional for indexing but means all project and founder data is publicly enumerable on-chain.

---

## License

MIT License. See `LICENSE` for full terms.