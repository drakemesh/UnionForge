;; title: UnionForge
;; version: 1.0.0
;; summary: Transparent on-chain tallying for union elections and bargaining ratification
;; description: UnionForge enables union locals to run tamper-proof officer elections
;;   and collective bargaining agreement (CBA) ratification votes on the Stacks blockchain.
;;   Every ballot is recorded on-chain so results are independently verifiable.

;; ============================================================
;; CONSTANTS
;; ============================================================

;; Contract deployer is the initial admin
(define-constant CONTRACT_OWNER tx-sender)

;; Error codes
(define-constant ERR_NOT_AUTHORIZED (err u1000))
(define-constant ERR_ALREADY_MEMBER (err u1001))
(define-constant ERR_NOT_MEMBER (err u1002))
(define-constant ERR_BALLOT_NOT_FOUND (err u1003))
(define-constant ERR_BALLOT_NOT_ACTIVE (err u1004))
(define-constant ERR_ALREADY_VOTED (err u1005))
(define-constant ERR_INVALID_OPTION (err u1006))
(define-constant ERR_BALLOT_STILL_ACTIVE (err u1007))
(define-constant ERR_BALLOT_ALREADY_FINALIZED (err u1008))
(define-constant ERR_INVALID_PARAMS (err u1009))
(define-constant ERR_NOT_ADMIN (err u1010))
(define-constant ERR_ALREADY_ADMIN (err u1011))

;; Ballot type constants
(define-constant BALLOT_TYPE_ELECTION u1)
(define-constant BALLOT_TYPE_RATIFICATION u2)

;; ============================================================
;; DATA VARS
;; ============================================================

;; Auto-incrementing ballot id counter
(define-data-var ballot-id-nonce uint u0)

;; Total registered union members
(define-data-var total-members uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Admins who can create ballots and manage members
(define-map admins principal bool)

;; Registered union members eligible to vote
(define-map members principal bool)

;; Core ballot metadata
(define-map ballots uint {
    title: (string-utf8 120),
    ballot-type: uint,
    creator: principal,
    options-count: uint,
    created-at: uint,
    end-block: uint,
    finalized: bool,
    total-votes: uint
})

;; Vote tally per (ballot-id, option-index)
(define-map ballot-option-votes { ballot-id: uint, option-index: uint } uint)

;; Option labels per (ballot-id, option-index)
(define-map ballot-option-labels { ballot-id: uint, option-index: uint } (string-utf8 80))

;; Track whether a member has voted on a given ballot
(define-map voter-record { ballot-id: uint, voter: principal } bool)

;; Winning option index stored after finalization
(define-map ballot-results uint { winning-option: uint, winning-votes: uint })

;; ============================================================
;; PRIVATE FUNCTIONS
;; ============================================================

;; Check if caller is an admin
(define-private (is-admin (caller principal))
    (default-to false (map-get? admins caller))
)

;; Check if caller is contract owner
(define-private (is-owner (caller principal))
    (is-eq caller CONTRACT_OWNER)
)

;; Check if caller is admin or owner
(define-private (is-authorized (caller principal))
    (or (is-owner caller) (is-admin caller))
)

;; Check if principal is a registered member
(define-private (is-member (who principal))
    (default-to false (map-get? members who))
)

;; ============================================================
;; PUBLIC FUNCTIONS - Admin management
;; ============================================================

;; Owner grants admin role
(define-public (add-admin (new-admin principal))
    (begin
        (asserts! (is-owner tx-sender) ERR_NOT_AUTHORIZED)
        (asserts! (not (is-admin new-admin)) ERR_ALREADY_ADMIN)
        (map-set admins new-admin true)
        (ok true)
    )
)

;; Owner revokes admin role
(define-public (remove-admin (admin principal))
    (begin
        (asserts! (is-owner tx-sender) ERR_NOT_AUTHORIZED)
        (map-set admins admin false)
        (ok true)
    )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Member management
;; ============================================================

;; Admin or owner registers a new union member
(define-public (register-member (member principal))
    (begin
        (asserts! (is-authorized tx-sender) ERR_NOT_ADMIN)
        (asserts! (not (is-member member)) ERR_ALREADY_MEMBER)
        (map-set members member true)
        (var-set total-members (+ (var-get total-members) u1))
        (ok true)
    )
)

;; Admin or owner removes a union member
(define-public (remove-member (member principal))
    (begin
        (asserts! (is-authorized tx-sender) ERR_NOT_ADMIN)
        (asserts! (is-member member) ERR_NOT_MEMBER)
        (map-set members member false)
        (var-set total-members (- (var-get total-members) u1))
        (ok true)
    )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Ballot creation
;; ============================================================

;; Create a new ballot (election or ratification)
;; option-labels is a list of up to 10 candidate / choice labels
(define-public (create-ballot
    (title (string-utf8 120))
    (ballot-type uint)
    (duration-blocks uint)
    (option-labels-list (list 10 (string-utf8 80)))
  )
    (let (
        (new-id (+ (var-get ballot-id-nonce) u1))
        (options-count (len option-labels-list))
        (end-block (+ stacks-block-height duration-blocks))
    )
        ;; Only authorized users may create ballots
        (asserts! (is-authorized tx-sender) ERR_NOT_ADMIN)
        ;; Must be a valid type
        (asserts! (or (is-eq ballot-type BALLOT_TYPE_ELECTION)
                      (is-eq ballot-type BALLOT_TYPE_RATIFICATION))
                  ERR_INVALID_PARAMS)
        ;; Must have at least 2 options
        (asserts! (>= options-count u2) ERR_INVALID_PARAMS)
        ;; Duration must be positive
        (asserts! (> duration-blocks u0) ERR_INVALID_PARAMS)

        ;; Store ballot metadata
        (map-set ballots new-id {
            title: title,
            ballot-type: ballot-type,
            creator: tx-sender,
            options-count: options-count,
            created-at: stacks-block-height,
            end-block: end-block,
            finalized: false,
            total-votes: u0
        })

        ;; Store each option label and initialize its vote count
        (store-option-label new-id u0 option-labels-list)

        ;; Advance nonce
        (var-set ballot-id-nonce new-id)
        (ok new-id)
    )
)

;; Recursively store option labels (max 10 depth via fold)
(define-private (store-option-label (ballot-id uint) (start-index uint) (labels (list 10 (string-utf8 80))))
    (fold store-option-label-iter labels { ballot-id: ballot-id, index: u0 })
)

(define-private (store-option-label-iter
    (label (string-utf8 80))
    (state { ballot-id: uint, index: uint })
  )
    (let (
        (bid (get ballot-id state))
        (idx (get index state))
    )
        (map-set ballot-option-labels { ballot-id: bid, option-index: idx } label)
        (map-set ballot-option-votes { ballot-id: bid, option-index: idx } u0)
        { ballot-id: bid, index: (+ idx u1) }
    )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Voting
;; ============================================================

;; Cast a vote on a ballot
(define-public (cast-vote (ballot-id uint) (option-index uint))
    (let (
        (ballot (unwrap! (map-get? ballots ballot-id) ERR_BALLOT_NOT_FOUND))
        (current-votes (default-to u0 (map-get? ballot-option-votes { ballot-id: ballot-id, option-index: option-index })))
    )
        ;; Voter must be a registered member
        (asserts! (is-member tx-sender) ERR_NOT_MEMBER)
        ;; Ballot must still be active (not past end-block)
        (asserts! (<= stacks-block-height (get end-block ballot)) ERR_BALLOT_NOT_ACTIVE)
        ;; Ballot must not be finalized
        (asserts! (not (get finalized ballot)) ERR_BALLOT_NOT_ACTIVE)
        ;; Voter must not have already voted on this ballot
        (asserts! (not (default-to false (map-get? voter-record { ballot-id: ballot-id, voter: tx-sender })))
                  ERR_ALREADY_VOTED)
        ;; Option index must be valid
        (asserts! (< option-index (get options-count ballot)) ERR_INVALID_OPTION)

        ;; Record vote
        (map-set voter-record { ballot-id: ballot-id, voter: tx-sender } true)
        (map-set ballot-option-votes { ballot-id: ballot-id, option-index: option-index } (+ current-votes u1))

        ;; Update total votes on ballot
        (map-set ballots ballot-id (merge ballot { total-votes: (+ (get total-votes ballot) u1) }))

        (ok true)
    )
)

;; ============================================================
;; PUBLIC FUNCTIONS - Finalization
;; ============================================================

;; Finalize a ballot after voting period ends.
;; Anyone can call this once the end-block has passed.
;; Iterates options to find the winner.
(define-public (finalize-ballot (ballot-id uint))
    (let (
        (ballot (unwrap! (map-get? ballots ballot-id) ERR_BALLOT_NOT_FOUND))
        (options-count (get options-count ballot))
    )
        ;; Voting period must have ended
        (asserts! (> stacks-block-height (get end-block ballot)) ERR_BALLOT_STILL_ACTIVE)
        ;; Must not already be finalized
        (asserts! (not (get finalized ballot)) ERR_BALLOT_ALREADY_FINALIZED)

        ;; Determine winner by iterating through options
        (let (
            (result (fold find-winner-iter
                (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9)
                { ballot-id: ballot-id, options-count: options-count, best-option: u0, best-votes: u0 }
            ))
        )
            ;; Store result
            (map-set ballot-results ballot-id {
                winning-option: (get best-option result),
                winning-votes: (get best-votes result)
            })
            ;; Mark finalized
            (map-set ballots ballot-id (merge ballot { finalized: true }))
            (ok {
                winning-option: (get best-option result),
                winning-votes: (get best-votes result),
                total-votes: (get total-votes ballot)
            })
        )
    )
)

;; Fold helper - compare each option's votes to find the winner
(define-private (find-winner-iter
    (option-index uint)
    (state { ballot-id: uint, options-count: uint, best-option: uint, best-votes: uint })
  )
    (if (>= option-index (get options-count state))
        state ;; skip indices beyond options-count
        (let (
            (votes (default-to u0 (map-get? ballot-option-votes { ballot-id: (get ballot-id state), option-index: option-index })))
        )
            (if (> votes (get best-votes state))
                (merge state { best-option: option-index, best-votes: votes })
                state
            )
        )
    )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

;; Get ballot metadata
(define-read-only (get-ballot (ballot-id uint))
    (map-get? ballots ballot-id)
)

;; Get vote count for a specific option
(define-read-only (get-option-votes (ballot-id uint) (option-index uint))
    (default-to u0 (map-get? ballot-option-votes { ballot-id: ballot-id, option-index: option-index }))
)

;; Get the label for a specific option
(define-read-only (get-option-label (ballot-id uint) (option-index uint))
    (map-get? ballot-option-labels { ballot-id: ballot-id, option-index: option-index })
)

;; Check if a member has voted on a ballot
(define-read-only (has-voted (ballot-id uint) (voter principal))
    (default-to false (map-get? voter-record { ballot-id: ballot-id, voter: voter }))
)

;; Get finalized ballot results
(define-read-only (get-ballot-results (ballot-id uint))
    (map-get? ballot-results ballot-id)
)

;; Check if a principal is a registered member
(define-read-only (get-is-member (who principal))
    (is-member who)
)

;; Check if a principal is an admin
(define-read-only (get-is-admin (who principal))
    (or (is-owner who) (is-admin who))
)

;; Get total registered members
(define-read-only (get-total-members)
    (var-get total-members)
)

;; Get the next ballot id (current nonce + 1)
(define-read-only (get-next-ballot-id)
    (+ (var-get ballot-id-nonce) u1)
)

;; Check if ballot is currently active for voting
(define-read-only (is-ballot-active (ballot-id uint))
    (match (map-get? ballots ballot-id)
        ballot (and (<= stacks-block-height (get end-block ballot))
                    (not (get finalized ballot)))
        false
    )
)

;; Get voter turnout as a tuple {votes, members}
(define-read-only (get-turnout (ballot-id uint))
    (match (map-get? ballots ballot-id)
        ballot (ok { total-votes: (get total-votes ballot), total-members: (var-get total-members) })
        ERR_BALLOT_NOT_FOUND
    )
)
