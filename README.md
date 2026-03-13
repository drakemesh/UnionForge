# UnionForge

**Version:** 1.0.0

Transparent on-chain tallying for union officer elections and collective bargaining agreement (CBA) ratification votes on the Stacks blockchain.

UnionForge enables union locals to run tamper-proof officer elections and CBA ratification votes where every ballot is recorded on-chain, making results independently verifiable by any member or third-party auditor. The contract supports role-based access control (owner and admins), member registration, ballot creation with up to 10 options, one-member-one-vote enforcement, and deterministic on-chain finalization.

---

## Table of Contents

- [Features](#features)
- [Architecture Overview](#architecture-overview)
- [Error Codes](#error-codes)
- [Contract Functions](#contract-functions)
  - [Admin Management](#admin-management)
  - [Member Management](#member-management)
  - [Ballot Creation](#ballot-creation)
  - [Voting](#voting)
  - [Finalization](#finalization)
  - [Read-Only Functions](#read-only-functions)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Features

- **Two ballot types** -- officer elections and collective bargaining ratification votes.
- **Role-based access control** -- a contract owner appoints admins; admins manage members and create ballots.
- **On-chain voter registration** -- only registered union members may cast votes.
- **One member, one vote** -- duplicate voting is rejected at the protocol level.
- **Up to 10 options per ballot** -- each option carries a human-readable label (up to 80 UTF-8 characters).
- **Block-height-based deadlines** -- voting windows are defined in Stacks blocks, removing reliance on wall-clock time.
- **Permissionless finalization** -- anyone can trigger finalization once the voting window closes, preventing result suppression.
- **Full on-chain auditability** -- vote tallies, voter participation records, and results are stored in contract maps and readable by any observer.

---

## Architecture Overview

```
CONTRACT_OWNER (deployer)
    |
    +-- add-admin / remove-admin
    |
ADMINS
    |
    +-- register-member / remove-member
    +-- create-ballot
    |
MEMBERS
    |
    +-- cast-vote
    |
ANY CALLER
    |
    +-- finalize-ballot (after end-block)
    +-- read-only queries
```

### Data Structures

| Map | Key | Value | Purpose |
|-----|-----|-------|---------|
| `admins` | `principal` | `bool` | Tracks admin status |
| `members` | `principal` | `bool` | Tracks registered union members |
| `ballots` | `uint` (ballot-id) | Tuple (see below) | Core ballot metadata |
| `ballot-option-votes` | `{ballot-id, option-index}` | `uint` | Vote tally per option |
| `ballot-option-labels` | `{ballot-id, option-index}` | `string-utf8 80` | Human-readable option label |
| `voter-record` | `{ballot-id, voter}` | `bool` | Prevents double-voting |
| `ballot-results` | `uint` (ballot-id) | `{winning-option, winning-votes}` | Stored after finalization |

**Ballot tuple schema:**

```
{
  title:         (string-utf8 120),
  ballot-type:   uint,            ;; 1 = election, 2 = ratification
  creator:       principal,
  options-count: uint,
  created-at:    uint,            ;; block height at creation
  end-block:     uint,            ;; last block in which votes are accepted
  finalized:     bool,
  total-votes:   uint
}
```

---

## Error Codes

| Code | Constant | Description |
|------|----------|-------------|
| `u1000` | `ERR_NOT_AUTHORIZED` | Caller is not the contract owner |
| `u1001` | `ERR_ALREADY_MEMBER` | Principal is already a registered member |
| `u1002` | `ERR_NOT_MEMBER` | Principal is not a registered member |
| `u1003` | `ERR_BALLOT_NOT_FOUND` | No ballot exists with the given ID |
| `u1004` | `ERR_BALLOT_NOT_ACTIVE` | Ballot voting window has closed or ballot is finalized |
| `u1005` | `ERR_ALREADY_VOTED` | Member has already voted on this ballot |
| `u1006` | `ERR_INVALID_OPTION` | Option index is out of range for the ballot |
| `u1007` | `ERR_BALLOT_STILL_ACTIVE` | Cannot finalize while voting window is still open |
| `u1008` | `ERR_BALLOT_ALREADY_FINALIZED` | Ballot has already been finalized |
| `u1009` | `ERR_INVALID_PARAMS` | Invalid ballot type, insufficient options, or zero duration |
| `u1010` | `ERR_NOT_ADMIN` | Caller is neither an admin nor the contract owner |
| `u1011` | `ERR_ALREADY_ADMIN` | Principal already has admin privileges |

---

## Contract Functions

### Admin Management

#### `add-admin`

Grants admin privileges to a principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|-----------|------|-------------|
| `new-admin` | `principal` | The address to promote to admin |

**Returns:** `(response bool uint)` -- `(ok true)` on success.

**Authorization:** Contract owner only.

---

#### `remove-admin`

Revokes admin privileges from a principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|-----------|------|-------------|
| `admin` | `principal` | The address to demote |

**Returns:** `(response bool uint)` -- `(ok true)` on success.

**Authorization:** Contract owner only.

---

### Member Management

#### `register-member`

Registers a principal as a union member, making them eligible to vote on ballots.

| Parameter | Type | Description |
|-----------|------|-------------|
| `member` | `principal` | The address to register |

**Returns:** `(response bool uint)` -- `(ok true)` on success. Increments the `total-members` counter.

**Authorization:** Contract owner or admin.

---

#### `remove-member`

Removes a principal from the union membership roster.

| Parameter | Type | Description |
|-----------|------|-------------|
| `member` | `principal` | The address to remove |

**Returns:** `(response bool uint)` -- `(ok true)` on success. Decrements the `total-members` counter.

**Authorization:** Contract owner or admin.

---

### Ballot Creation

#### `create-ballot`

Creates a new ballot (election or ratification vote) with a title, type, voting duration, and a list of option labels.

| Parameter | Type | Description |
|-----------|------|-------------|
| `title` | `string-utf8 120` | Descriptive title for the ballot |
| `ballot-type` | `uint` | `u1` for officer election, `u2` for CBA ratification |
| `duration-blocks` | `uint` | Number of Stacks blocks the voting window remains open (must be > 0) |
| `option-labels-list` | `list 10 (string-utf8 80)` | List of 2--10 candidate or choice labels |

**Returns:** `(response uint uint)` -- `(ok <new-ballot-id>)` on success.

**Authorization:** Contract owner or admin.

**Validation rules:**
- `ballot-type` must be `u1` or `u2`.
- `option-labels-list` must contain at least 2 entries.
- `duration-blocks` must be greater than 0.

---

### Voting

#### `cast-vote`

Casts a single vote on an active ballot. Each registered member may vote exactly once per ballot.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ID of the ballot to vote on |
| `option-index` | `uint` | Zero-based index of the chosen option |

**Returns:** `(response bool uint)` -- `(ok true)` on success.

**Authorization:** Registered union members only.

**Validation rules:**
- Caller must be a registered member.
- Ballot must exist and not be finalized.
- Current block height must be at or before the ballot's `end-block`.
- Caller must not have already voted on this ballot.
- `option-index` must be less than the ballot's `options-count`.

---

### Finalization

#### `finalize-ballot`

Finalizes a ballot after its voting window has closed. Iterates through all options to determine the winner (highest vote count). The result is stored on-chain. This function is permissionless -- any caller may trigger finalization.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ID of the ballot to finalize |

**Returns:** `(response {winning-option: uint, winning-votes: uint, total-votes: uint} uint)` -- a tuple containing the winning option index, its vote count, and the total votes cast.

**Authorization:** Any caller (permissionless).

**Validation rules:**
- Current block height must be strictly greater than the ballot's `end-block`.
- Ballot must not already be finalized.

**Note:** In the event of a tie, the option with the lower index wins because the fold iterator only replaces the current best on a strict greater-than comparison.

---

### Read-Only Functions

#### `get-ballot`

Returns the full metadata tuple for a ballot, or `none` if the ballot does not exist.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID to look up |

**Returns:** `(optional {title, ballot-type, creator, options-count, created-at, end-block, finalized, total-votes})`

---

#### `get-option-votes`

Returns the current vote count for a specific option on a ballot.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |
| `option-index` | `uint` | Zero-based option index |

**Returns:** `uint` -- vote count (defaults to `u0` if not found).

---

#### `get-option-label`

Returns the label string for a specific option on a ballot.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |
| `option-index` | `uint` | Zero-based option index |

**Returns:** `(optional (string-utf8 80))`

---

#### `has-voted`

Checks whether a given principal has already voted on a specific ballot.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |
| `voter` | `principal` | The address to check |

**Returns:** `bool` -- `true` if the principal has voted, `false` otherwise.

---

#### `get-ballot-results`

Returns the finalized result for a ballot, or `none` if the ballot has not been finalized.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |

**Returns:** `(optional {winning-option: uint, winning-votes: uint})`

---

#### `get-is-member`

Checks whether a principal is a registered union member.

| Parameter | Type | Description |
|-----------|------|-------------|
| `who` | `principal` | The address to check |

**Returns:** `bool`

---

#### `get-is-admin`

Checks whether a principal is an admin or the contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `who` | `principal` | The address to check |

**Returns:** `bool`

---

#### `get-total-members`

Returns the total number of currently registered union members.

**Parameters:** None.

**Returns:** `uint`

---

#### `get-next-ballot-id`

Returns the ID that will be assigned to the next created ballot.

**Parameters:** None.

**Returns:** `uint`

---

#### `is-ballot-active`

Checks whether a ballot is currently open for voting (block height is within range and ballot is not finalized).

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |

**Returns:** `bool`

---

#### `get-turnout`

Returns voter turnout data for a ballot as a tuple containing the number of votes cast and the current total membership.

| Parameter | Type | Description |
|-----------|------|-------------|
| `ballot-id` | `uint` | The ballot ID |

**Returns:** `(response {total-votes: uint, total-members: uint} uint)`

**Note:** `total-members` reflects the membership count at the time of the query, not at the time the ballot was created.

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Stacks CLI](https://docs.stacks.co/references/stacks-cli) (for mainnet/testnet deployment)

### Project Setup

1. Create a new Clarinet project:

```bash
clarinet new union-forge
cd union-forge
```

2. Create the contract file:

```bash
clarinet contract new union-forge
```

3. Replace the contents of `contracts/union-forge.clar` with the UnionForge contract source code.

4. Verify the contract compiles:

```bash
clarinet check
```

---

## Testing

### Using the Clarinet Console

Launch an interactive REPL with the contract deployed to a local simulated chain:

```bash
clarinet console
```

**Example session:**

```clarity
;; Register a member (as deployer/owner)
(contract-call? .union-forge register-member 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM)

;; Create an election ballot with 3 candidates, open for 100 blocks
(contract-call? .union-forge create-ballot
    u"2026 Officer Election"
    u1
    u100
    (list u"Alice Johnson" u"Bob Martinez" u"Carol Lee"))

;; Cast a vote as the registered member (switch sender in console first)
(contract-call? .union-forge cast-vote u1 u0)

;; Check vote count for option 0
(contract-call? .union-forge get-option-votes u1 u0)

;; Check if ballot is active
(contract-call? .union-forge is-ballot-active u1)
```

### Writing Unit Tests

Create test files under the `tests/` directory. Clarinet supports tests written in TypeScript using the Clarinet SDK:

```bash
# Run all tests
clarinet test
```

Recommended test scenarios:

- Owner can add and remove admins.
- Admins can register and remove members.
- Non-admins cannot create ballots or manage members.
- Members can cast exactly one vote per ballot.
- Non-members cannot vote.
- Votes are rejected after the voting window closes.
- Finalization fails while the ballot is still active.
- Finalization correctly identifies the winning option.
- Double finalization is rejected.
- Tie-breaking favors the lower option index.

---

## Deployment

### Testnet Deployment

1. Configure your deployment plan in `settings/Devnet.toml` or generate a testnet plan:

```bash
clarinet deployments generate --testnet
```

2. Review and edit `deployments/default.testnet-plan.yaml` to confirm the deployer address and contract name.

3. Deploy to testnet:

```bash
clarinet deployments apply --testnet
```

4. Verify the deployment on the [Stacks Explorer](https://explorer.stacks.co/?chain=testnet).

### Mainnet Deployment

1. Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet
```

2. Review `deployments/default.mainnet-plan.yaml` carefully. Confirm the deployer wallet, contract name, and that you are ready to commit STX for transaction fees.

3. Deploy to mainnet:

```bash
clarinet deployments apply --mainnet
```

4. After the transaction confirms, the contract is live. The deployer address becomes `CONTRACT_OWNER` permanently.

### Post-Deployment Setup

Once deployed, the contract owner should perform the following setup steps:

1. **Appoint admins** -- call `add-admin` for each union officer who will manage ballots and membership.
2. **Register members** -- call `register-member` for each eligible union member. This can be done in batches by an admin.
3. **Create the first ballot** -- call `create-ballot` with the appropriate type, title, duration, and options.

---

## Security Considerations

- **Immutable owner.** The `CONTRACT_OWNER` is set to `tx-sender` at deployment time and cannot be changed. Ensure the deploying wallet is secured and backed up.
- **Admin trust model.** Admins can register or remove members and create ballots. Only grant admin privileges to trusted union officers.
- **Tie-breaking.** In the event of a tie, the option with the lowest index wins. Stakeholders should be informed of this rule before ballot creation.
- **Membership snapshot.** The `get-turnout` function reports current membership, not membership at ballot creation time. Members added or removed during a voting window may affect turnout percentages but not existing votes.
- **No vote delegation.** The contract does not support proxy voting or delegation. Each member must submit their own transaction.
- **Block-height timing.** Voting deadlines are based on Stacks block height, not wall-clock time. Average Stacks block time varies; plan duration accordingly.
- **Option limit.** Ballots support a maximum of 10 options. For elections with more than 10 candidates, consider a multi-round process.

---

## License

This project is unlicensed. Add a `LICENSE` file to specify your preferred license terms.