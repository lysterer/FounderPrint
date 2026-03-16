;; FounderPrint
;; Tracks project-founder execution history:
;;   - Milestone delivery
;;   - Treasury stewardship
;;   - Community follow-through
;;
;; Each founder has a reputation score built from on-chain evidence.
;; Projects are registered and linked to a founder (principal).
;; Milestones are submitted, verified by authorized verifiers, and scored.
;; Treasury events record inflows, outflows, and misuse flags.
;; Community votes record follow-through ratings from participants.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-FOUNDER           (err u101))
(define-constant ERR-NOT-VERIFIER          (err u102))
(define-constant ERR-PROJECT-NOT-FOUND     (err u103))
(define-constant ERR-MILESTONE-NOT-FOUND   (err u104))
(define-constant ERR-ALREADY-EXISTS        (err u105))
(define-constant ERR-INVALID-SCORE         (err u106))
(define-constant ERR-INVALID-AMOUNT        (err u107))
(define-constant ERR-ALREADY-VERIFIED      (err u108))
(define-constant ERR-ALREADY-VOTED         (err u109))
(define-constant ERR-PROJECT-CLOSED        (err u110))
(define-constant ERR-INVALID-STATUS        (err u111))
(define-constant ERR-UNAUTHORIZED          (err u112))

;; Milestone status codes
(define-constant STATUS-PENDING    u0)
(define-constant STATUS-VERIFIED   u1)
(define-constant STATUS-REJECTED   u2)
(define-constant STATUS-DISPUTED   u3)

;; Project status codes
(define-constant PROJECT-ACTIVE    u0)
(define-constant PROJECT-COMPLETED u1)
(define-constant PROJECT-ABANDONED u2)

;; Score ceiling (0-100)
(define-constant MAX-SCORE u100)

;; ---------------------------------------------------------------------------
;; Data vars
;; ---------------------------------------------------------------------------

(define-data-var project-nonce uint u0)
(define-data-var milestone-nonce uint u0)
(define-data-var treasury-event-nonce uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Authorized verifiers: can verify/reject milestones
(define-map verifiers
  { verifier: principal }
  { active: bool, added-at: uint }
)

;; Project registry
(define-map projects
  { project-id: uint }
  {
    founder:          principal,
    name:             (string-ascii 64),
    description:      (string-ascii 256),
    status:           uint,
    created-at:       uint,
    updated-at:       uint,
    milestone-count:  uint,
    treasury-balance: uint
  }
)

;; Founder -> project index (enables listing all projects per founder)
(define-map founder-project-count
  { founder: principal }
  { count: uint }
)

(define-map founder-projects
  { founder: principal, index: uint }
  { project-id: uint }
)

;; Milestone registry
(define-map milestones
  { milestone-id: uint }
  {
    project-id:     uint,
    founder:        principal,
    title:          (string-ascii 64),
    description:    (string-ascii 256),
    due-height:     uint,
    status:         uint,
    delivery-score: uint,
    submitted-at:   uint,
    verified-at:    uint,
    verifier:       (optional principal),
    verifier-note:  (string-ascii 128)
  }
)

;; Treasury event log
(define-map treasury-events
  { event-id: uint }
  {
    project-id:  uint,
    founder:     principal,
    event-type:  (string-ascii 16),
    amount:      uint,
    description: (string-ascii 128),
    flagged:     bool,
    recorded-at: uint,
    recorded-by: principal
  }
)

;; Community follow-through votes per milestone
(define-map community-votes
  { milestone-id: uint, voter: principal }
  {
    rating:    uint,
    comment:   (string-ascii 128),
    voted-at:  uint
  }
)

;; Aggregate vote tallies per milestone
(define-map vote-tallies
  { milestone-id: uint }
  {
    total-rating: uint,
    vote-count:   uint
  }
)

;; Founder reputation summary
(define-map founder-reputation
  { founder: principal }
  {
    total-milestones:     uint,
    verified-milestones:  uint,
    rejected-milestones:  uint,
    delivery-score-sum:   uint,
    treasury-flags:       uint,
    community-score-sum:  uint,
    community-vote-count: uint,
    last-updated:         uint
  }
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-verifier (addr principal))
  (match (map-get? verifiers { verifier: addr })
    entry (get active entry)
    false
  )
)

;; Ensure a reputation record exists for a founder; initialise if absent
(define-private (ensure-reputation (founder principal))
  (if (is-none (map-get? founder-reputation { founder: founder }))
    (map-set founder-reputation
      { founder: founder }
      {
        total-milestones:     u0,
        verified-milestones:  u0,
        rejected-milestones:  u0,
        delivery-score-sum:   u0,
        treasury-flags:       u0,
        community-score-sum:  u0,
        community-vote-count: u0,
        last-updated:         stacks-block-height
      }
    )
    true
  )
)

;; ---------------------------------------------------------------------------
;; Owner: verifier management
;; ---------------------------------------------------------------------------

(define-public (add-verifier (addr principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-none (map-get? verifiers { verifier: addr })) ERR-ALREADY-EXISTS)
    (ok (map-set verifiers
      { verifier: addr }
      { active: true, added-at: stacks-block-height }
    ))
  )
)

(define-public (remove-verifier (addr principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-some (map-get? verifiers { verifier: addr })) ERR-NOT-VERIFIER)
    (ok (map-set verifiers
      { verifier: addr }
      {
        active:    false,
        added-at:  (get added-at (unwrap-panic (map-get? verifiers { verifier: addr })))
      }
    ))
  )
)

;; ---------------------------------------------------------------------------
;; Project management
;; ---------------------------------------------------------------------------

(define-public (register-project
    (name        (string-ascii 64))
    (description (string-ascii 256))
  )
  (let (
    (project-id (+ (var-get project-nonce) u1))
  )
    (var-set project-nonce project-id)
    (ensure-reputation tx-sender)
    (map-set projects
      { project-id: project-id }
      {
        founder:          tx-sender,
        name:             name,
        description:      description,
        status:           PROJECT-ACTIVE,
        created-at:       stacks-block-height,
        updated-at:       stacks-block-height,
        milestone-count:  u0,
        treasury-balance: u0
      }
    )
    (let (
      (current-count
        (default-to u0 (get count (map-get? founder-project-count { founder: tx-sender }))))
    )
      (map-set founder-project-count { founder: tx-sender } { count: (+ current-count u1) })
      (map-set founder-projects
        { founder: tx-sender, index: current-count }
        { project-id: project-id }
      )
    )
    (ok project-id)
  )
)

(define-public (close-project (project-id uint) (new-status uint))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get founder project)) ERR-NOT-FOUNDER)
    (asserts! (is-eq (get status project) PROJECT-ACTIVE) ERR-PROJECT-CLOSED)
    (asserts!
      (or (is-eq new-status PROJECT-COMPLETED) (is-eq new-status PROJECT-ABANDONED))
      ERR-INVALID-STATUS
    )
    (ok (map-set projects
      { project-id: project-id }
      (merge project { status: new-status, updated-at: stacks-block-height })
    ))
  )
)

;; Owner can force-close a project (e.g., in response to fraud)
(define-public (admin-close-project (project-id uint) (new-status uint))
  (let (
    (project (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
  )
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts!
      (or (is-eq new-status PROJECT-COMPLETED) (is-eq new-status PROJECT-ABANDONED))
      ERR-INVALID-STATUS
    )
    (ok (map-set projects
      { project-id: project-id }
      (merge project { status: new-status, updated-at: stacks-block-height })
    ))
  )
)

;; ---------------------------------------------------------------------------
;; Milestone management
;; ---------------------------------------------------------------------------

(define-public (submit-milestone
    (project-id  uint)
    (title       (string-ascii 64))
    (description (string-ascii 256))
    (due-height  uint)
  )
  (let (
    (project      (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
    (milestone-id (+ (var-get milestone-nonce) u1))
  )
    (asserts! (is-eq tx-sender (get founder project)) ERR-NOT-FOUNDER)
    (asserts! (is-eq (get status project) PROJECT-ACTIVE) ERR-PROJECT-CLOSED)
    (var-set milestone-nonce milestone-id)
    (map-set projects
      { project-id: project-id }
      (merge project {
        milestone-count: (+ (get milestone-count project) u1),
        updated-at:      stacks-block-height
      })
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: tx-sender })))
    )
      (map-set founder-reputation
        { founder: tx-sender }
        (merge rep {
          total-milestones: (+ (get total-milestones rep) u1),
          last-updated:     stacks-block-height
        })
      )
    )
    (map-set vote-tallies
      { milestone-id: milestone-id }
      { total-rating: u0, vote-count: u0 }
    )
    (map-set milestones
      { milestone-id: milestone-id }
      {
        project-id:     project-id,
        founder:        tx-sender,
        title:          title,
        description:    description,
        due-height:     due-height,
        status:         STATUS-PENDING,
        delivery-score: u0,
        submitted-at:   stacks-block-height,
        verified-at:    u0,
        verifier:       none,
        verifier-note:  ""
      }
    )
    (ok milestone-id)
  )
)

(define-public (verify-milestone
    (milestone-id   uint)
    (delivery-score uint)
    (note           (string-ascii 128))
  )
  (let (
    (ms (unwrap! (map-get? milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
  )
    (asserts! (is-verifier tx-sender) ERR-NOT-VERIFIER)
    (asserts! (is-eq (get status ms) STATUS-PENDING) ERR-ALREADY-VERIFIED)
    (asserts! (<= delivery-score MAX-SCORE) ERR-INVALID-SCORE)
    (map-set milestones
      { milestone-id: milestone-id }
      (merge ms {
        status:         STATUS-VERIFIED,
        delivery-score: delivery-score,
        verified-at:    stacks-block-height,
        verifier:       (some tx-sender),
        verifier-note:  note
      })
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: (get founder ms) })))
    )
      (map-set founder-reputation
        { founder: (get founder ms) }
        (merge rep {
          verified-milestones: (+ (get verified-milestones rep) u1),
          delivery-score-sum:  (+ (get delivery-score-sum rep) delivery-score),
          last-updated:        stacks-block-height
        })
      )
    )
    (ok true)
  )
)

(define-public (reject-milestone
    (milestone-id uint)
    (note         (string-ascii 128))
  )
  (let (
    (ms (unwrap! (map-get? milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
  )
    (asserts! (is-verifier tx-sender) ERR-NOT-VERIFIER)
    (asserts! (is-eq (get status ms) STATUS-PENDING) ERR-ALREADY-VERIFIED)
    (map-set milestones
      { milestone-id: milestone-id }
      (merge ms {
        status:        STATUS-REJECTED,
        verified-at:   stacks-block-height,
        verifier:      (some tx-sender),
        verifier-note: note
      })
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: (get founder ms) })))
    )
      (map-set founder-reputation
        { founder: (get founder ms) }
        (merge rep {
          rejected-milestones: (+ (get rejected-milestones rep) u1),
          last-updated:        stacks-block-height
        })
      )
    )
    (ok true)
  )
)

;; Founder raises a dispute after a rejection
(define-public (dispute-milestone (milestone-id uint))
  (let (
    (ms (unwrap! (map-get? milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
  )
    (asserts! (is-eq tx-sender (get founder ms)) ERR-NOT-FOUNDER)
    (asserts! (is-eq (get status ms) STATUS-REJECTED) ERR-INVALID-STATUS)
    (ok (map-set milestones
      { milestone-id: milestone-id }
      (merge ms { status: STATUS-DISPUTED })
    ))
  )
)

;; Owner resolves a disputed milestone
(define-public (resolve-dispute
    (milestone-id   uint)
    (new-status     uint)
    (delivery-score uint)
    (note           (string-ascii 128))
  )
  (let (
    (ms (unwrap! (map-get? milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
  )
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-eq (get status ms) STATUS-DISPUTED) ERR-INVALID-STATUS)
    (asserts!
      (or (is-eq new-status STATUS-VERIFIED) (is-eq new-status STATUS-REJECTED))
      ERR-INVALID-STATUS
    )
    (asserts! (<= delivery-score MAX-SCORE) ERR-INVALID-SCORE)
    (map-set milestones
      { milestone-id: milestone-id }
      (merge ms {
        status:         new-status,
        delivery-score: delivery-score,
        verified-at:    stacks-block-height,
        verifier:       (some tx-sender),
        verifier-note:  note
      })
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: (get founder ms) })))
    )
      (if (is-eq new-status STATUS-VERIFIED)
        (map-set founder-reputation
          { founder: (get founder ms) }
          (merge rep {
            verified-milestones: (+ (get verified-milestones rep) u1),
            delivery-score-sum:  (+ (get delivery-score-sum rep) delivery-score),
            last-updated:        stacks-block-height
          })
        )
        (map-set founder-reputation
          { founder: (get founder ms) }
          (merge rep {
            rejected-milestones: (+ (get rejected-milestones rep) u1),
            last-updated:        stacks-block-height
          })
        )
      )
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Treasury stewardship
;; ---------------------------------------------------------------------------

(define-public (record-treasury-inflow
    (project-id  uint)
    (amount      uint)
    (description (string-ascii 128))
  )
  (let (
    (project  (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
    (event-id (+ (var-get treasury-event-nonce) u1))
  )
    (asserts!
      (or (is-eq tx-sender (get founder project)) (is-owner))
      ERR-UNAUTHORIZED
    )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (var-set treasury-event-nonce event-id)
    (map-set projects
      { project-id: project-id }
      (merge project {
        treasury-balance: (+ (get treasury-balance project) amount),
        updated-at:       stacks-block-height
      })
    )
    (ok (map-set treasury-events
      { event-id: event-id }
      {
        project-id:  project-id,
        founder:     (get founder project),
        event-type:  "inflow",
        amount:      amount,
        description: description,
        flagged:     false,
        recorded-at: stacks-block-height,
        recorded-by: tx-sender
      }
    ))
  )
)

(define-public (record-treasury-outflow
    (project-id  uint)
    (amount      uint)
    (description (string-ascii 128))
  )
  (let (
    (project  (unwrap! (map-get? projects { project-id: project-id }) ERR-PROJECT-NOT-FOUND))
    (event-id (+ (var-get treasury-event-nonce) u1))
  )
    (asserts!
      (or (is-eq tx-sender (get founder project)) (is-owner))
      ERR-UNAUTHORIZED
    )
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (var-set treasury-event-nonce event-id)
    (map-set projects
      { project-id: project-id }
      (merge project {
        treasury-balance: (if (>= (get treasury-balance project) amount)
                            (- (get treasury-balance project) amount)
                            u0),
        updated-at: stacks-block-height
      })
    )
    (ok (map-set treasury-events
      { event-id: event-id }
      {
        project-id:  project-id,
        founder:     (get founder project),
        event-type:  "outflow",
        amount:      amount,
        description: description,
        flagged:     false,
        recorded-at: stacks-block-height,
        recorded-by: tx-sender
      }
    ))
  )
)

;; Verifier or owner can flag a treasury event as potential misuse
(define-public (flag-treasury-event
    (event-id    uint)
    (description (string-ascii 128))
  )
  (let (
    (event   (unwrap! (map-get? treasury-events { event-id: event-id }) ERR-MILESTONE-NOT-FOUND))
    (flag-id (+ (var-get treasury-event-nonce) u1))
  )
    (asserts! (or (is-verifier tx-sender) (is-owner)) ERR-NOT-VERIFIER)
    (var-set treasury-event-nonce flag-id)
    (map-set treasury-events
      { event-id: flag-id }
      {
        project-id:  (get project-id event),
        founder:     (get founder event),
        event-type:  "misuse-flag",
        amount:      (get amount event),
        description: description,
        flagged:     true,
        recorded-at: stacks-block-height,
        recorded-by: tx-sender
      }
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: (get founder event) })))
    )
      (map-set founder-reputation
        { founder: (get founder event) }
        (merge rep {
          treasury-flags: (+ (get treasury-flags rep) u1),
          last-updated:   stacks-block-height
        })
      )
    )
    (ok flag-id)
  )
)

;; ---------------------------------------------------------------------------
;; Community follow-through voting
;; ---------------------------------------------------------------------------

(define-public (cast-followthrough-vote
    (milestone-id uint)
    (rating       uint)
    (comment      (string-ascii 128))
  )
  (let (
    (ms (unwrap! (map-get? milestones { milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
  )
    ;; Only verified milestones may be rated
    (asserts! (is-eq (get status ms) STATUS-VERIFIED) ERR-INVALID-STATUS)
    ;; Prevent founder self-rating
    (asserts! (not (is-eq tx-sender (get founder ms))) ERR-UNAUTHORIZED)
    ;; One vote per address per milestone
    (asserts!
      (is-none (map-get? community-votes { milestone-id: milestone-id, voter: tx-sender }))
      ERR-ALREADY-VOTED
    )
    (asserts! (<= rating MAX-SCORE) ERR-INVALID-SCORE)
    (map-set community-votes
      { milestone-id: milestone-id, voter: tx-sender }
      { rating: rating, comment: comment, voted-at: stacks-block-height }
    )
    (let (
      (tally (default-to { total-rating: u0, vote-count: u0 }
               (map-get? vote-tallies { milestone-id: milestone-id })))
    )
      (map-set vote-tallies
        { milestone-id: milestone-id }
        {
          total-rating: (+ (get total-rating tally) rating),
          vote-count:   (+ (get vote-count tally) u1)
        }
      )
    )
    (let (
      (rep (unwrap-panic (map-get? founder-reputation { founder: (get founder ms) })))
    )
      (map-set founder-reputation
        { founder: (get founder ms) }
        (merge rep {
          community-score-sum:  (+ (get community-score-sum rep) rating),
          community-vote-count: (+ (get community-vote-count rep) u1),
          last-updated:         stacks-block-height
        })
      )
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Read-only queries
;; ---------------------------------------------------------------------------

(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones { milestone-id: milestone-id })
)

(define-read-only (get-treasury-event (event-id uint))
  (map-get? treasury-events { event-id: event-id })
)

(define-read-only (get-founder-reputation (founder principal))
  (map-get? founder-reputation { founder: founder })
)

(define-read-only (get-vote-tally (milestone-id uint))
  (map-get? vote-tallies { milestone-id: milestone-id })
)

(define-read-only (get-community-vote (milestone-id uint) (voter principal))
  (map-get? community-votes { milestone-id: milestone-id, voter: voter })
)

(define-read-only (get-verifier-info (addr principal))
  (map-get? verifiers { verifier: addr })
)

(define-read-only (get-founder-project-count (founder principal))
  (default-to u0 (get count (map-get? founder-project-count { founder: founder })))
)

(define-read-only (get-founder-project-at (founder principal) (index uint))
  (map-get? founder-projects { founder: founder, index: index })
)

(define-read-only (get-project-nonce)
  (var-get project-nonce)
)

(define-read-only (get-milestone-nonce)
  (var-get milestone-nonce)
)

(define-read-only (get-treasury-event-nonce)
  (var-get treasury-event-nonce)
)

;; Average delivery score for a founder (0 if no verified milestones)
(define-read-only (get-avg-delivery-score (founder principal))
  (match (map-get? founder-reputation { founder: founder })
    rep
      (if (> (get verified-milestones rep) u0)
        (/ (get delivery-score-sum rep) (get verified-milestones rep))
        u0)
    u0
  )
)

;; Average community follow-through score for a founder (0 if no votes)
(define-read-only (get-avg-community-score (founder principal))
  (match (map-get? founder-reputation { founder: founder })
    rep
      (if (> (get community-vote-count rep) u0)
        (/ (get community-score-sum rep) (get community-vote-count rep))
        u0)
    u0
  )
)

;; Composite score: 60% delivery + 40% community, range 0-100
(define-read-only (get-composite-score (founder principal))
  (match (map-get? founder-reputation { founder: founder })
    rep
      (let (
        (avg-del (if (> (get verified-milestones rep) u0)
                   (/ (get delivery-score-sum rep) (get verified-milestones rep))
                   u0))
        (avg-com (if (> (get community-vote-count rep) u0)
                   (/ (get community-score-sum rep) (get community-vote-count rep))
                   u0))
      )
        (/ (+ (* avg-del u60) (* avg-com u40)) u100)
      )
    u0
  )
)

;; Milestone completion rate as a percentage (0-100) for a founder
(define-read-only (get-completion-rate (founder principal))
  (match (map-get? founder-reputation { founder: founder })
    rep
      (if (> (get total-milestones rep) u0)
        (/ (* (get verified-milestones rep) u100) (get total-milestones rep))
        u0)
    u0
  )
)
