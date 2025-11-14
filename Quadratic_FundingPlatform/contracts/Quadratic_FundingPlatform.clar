;; Quadratic Funding Platform Smart Contract
;; Implements quadratic funding mechanism for public goods funding

;; Error codes
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-ROUND-NOT-ACTIVE (err u102))
(define-constant ERR-ROUND-ENDED (err u103))
(define-constant ERR-ROUND-ACTIVE (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-ALREADY-EXISTS (err u106))
(define-constant ERR-PROJECT-NOT-APPROVED (err u107))
(define-constant ERR-ALREADY-CONTRIBUTED (err u108))
(define-constant ERR-ROUND-NOT-ENDED (err u109))
(define-constant ERR-ALREADY-DISTRIBUTED (err u110))
(define-constant ERR-INSUFFICIENT-MATCHING (err u111))
(define-constant ERR-INVALID-DURATION (err u112))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-CONTRIBUTION u1000000) ;; 1 STX minimum

;; Data variables
(define-data-var round-nonce uint u0)
(define-data-var project-nonce uint u0)
(define-data-var platform-fee-percent uint u2) ;; 2% platform fee

;; Funding round statuses
(define-constant STATUS-PENDING u0)
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-ENDED u2)
(define-constant STATUS-DISTRIBUTED u3)

;; Data maps

;; Funding rounds
(define-map funding-rounds
  uint
  {
    name: (string-ascii 100),
    description: (string-utf8 500),
    matching-pool: uint,
    total-contributions: uint,
    start-block: uint,
    end-block: uint,
    duration-blocks: uint,
    status: uint,
    admin: principal,
    distributed: bool
  }
)

;; Projects in each round
(define-map projects
  uint
  {
    round-id: uint,
    owner: principal,
    name: (string-ascii 100),
    description: (string-utf8 1000),
    total-contributions: uint,
    contributor-count: uint,
    is-approved: bool,
    matching-amount: uint
  }
)

;; Contributions tracking
(define-map contributions
  { project-id: uint, contributor: principal }
  {
    amount: uint,
    contribution-block: uint
  }
)

;; Track all projects in a round
(define-map round-projects
  uint
  (list 200 uint)
)

;; Track user's projects
(define-map user-projects
  principal
  (list 50 uint)
)

;; Track project contributors
(define-map project-contributors
  uint
  (list 500 principal)
)

;; Track user contributions to rounds
(define-map user-round-contributions
  { user: principal, round-id: uint }
  uint
)

;; Read-only functions

(define-read-only (get-round (round-id uint))
  (map-get? funding-rounds round-id)
)

(define-read-only (get-project (project-id uint))
  (map-get? projects project-id)
)

(define-read-only (get-contribution (project-id uint) (contributor principal))
  (map-get? contributions { project-id: project-id, contributor: contributor })
)

(define-read-only (get-round-projects (round-id uint))
  (default-to (list) (map-get? round-projects round-id))
)

(define-read-only (get-user-projects (user principal))
  (default-to (list) (map-get? user-projects user))
)

(define-read-only (get-project-contributors (project-id uint))
  (default-to (list) (map-get? project-contributors project-id))
)

(define-read-only (is-round-active (round-id uint))
  (match (map-get? funding-rounds round-id)
    round
      (let
        (
          (current-block burn-block-height)
        )
        (and
          (is-eq (get status round) STATUS-ACTIVE)
          (>= current-block (get start-block round))
          (< current-block (get end-block round))
        )
      )
    false
  )
)

(define-read-only (get-user-round-total (user principal) (round-id uint))
  (default-to u0 (map-get? user-round-contributions { user: user, round-id: round-id }))
)

;; Calculate quadratic funding match for a project
;; Formula: (sum of sqrt(contributions))^2
(define-read-only (calculate-project-qf-score (project-id uint))
  (match (map-get? projects project-id)
    project
      (let
        (
          (contributors (get-project-contributors project-id))
          (sqrt-sum (fold calculate-sqrt-sum contributors u0))
        )
        ;; Return the square of the sum of square roots
        (* sqrt-sum sqrt-sum)
      )
    u0
  )
)

;; Helper function for fold to calculate sum of square roots
(define-private (calculate-sqrt-sum (contributor principal) (sum-so-far uint))
  (match (get-contribution (var-get project-nonce) contributor)
    contribution
      (+ sum-so-far (sqrti (get amount contribution)))
    sum-so-far
  )
)

;; Administrative functions

;; Create a new funding round
(define-public (create-round 
  (name (string-ascii 100))
  (description (string-utf8 500))
  (matching-pool uint)
  (duration-blocks uint))
  (let
    (
      (round-id (var-get round-nonce))
      (start-block burn-block-height)
      (end-block (+ start-block duration-blocks))
    )
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (> duration-blocks u0) ERR-INVALID-DURATION)
    (asserts! (> matching-pool u0) ERR-INVALID-AMOUNT)
    
    ;; Transfer matching pool to contract
    (try! (stx-transfer? matching-pool tx-sender (as-contract tx-sender)))
    
    ;; Create round
    (map-set funding-rounds round-id
      {
        name: name,
        description: description,
        matching-pool: matching-pool,
        total-contributions: u0,
        start-block: start-block,
        end-block: end-block,
        duration-blocks: duration-blocks,
        status: STATUS-PENDING,
        admin: tx-sender,
        distributed: false
      }
    )
    
    (var-set round-nonce (+ round-id u1))
    (ok round-id)
  )
)

;; Start a funding round
(define-public (start-round (round-id uint))
  (let
    (
      (round (unwrap! (map-get? funding-rounds round-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get admin round)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status round) STATUS-PENDING) ERR-ROUND-ACTIVE)
    
    (map-set funding-rounds round-id
      (merge round { 
        status: STATUS-ACTIVE,
        start-block: burn-block-height,
        end-block: (+ burn-block-height (get duration-blocks round))
      })
    )
    
    (ok true)
  )
)

;; End a funding round
(define-public (end-round (round-id uint))
  (let
    (
      (round (unwrap! (map-get? funding-rounds round-id) ERR-NOT-FOUND))
      (current-block burn-block-height)
    )
    (asserts! (is-eq tx-sender (get admin round)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status round) STATUS-ACTIVE) ERR-ROUND-NOT-ACTIVE)
    (asserts! (>= current-block (get end-block round)) ERR-ROUND-ACTIVE)
    
    (map-set funding-rounds round-id
      (merge round { status: STATUS-ENDED })
    )
    
    (ok true)
  )
)

;; Project functions

;; Submit a project to a funding round
(define-public (submit-project
  (round-id uint)
  (name (string-ascii 100))
  (description (string-utf8 1000)))
  (let
    (
      (project-id (var-get project-nonce))
      (round (unwrap! (map-get? funding-rounds round-id) ERR-NOT-FOUND))
      (round-project-list (get-round-projects round-id))
      (user-project-list (get-user-projects tx-sender))
    )
    (asserts! (is-eq (get status round) STATUS-PENDING) ERR-ROUND-ACTIVE)
    
    ;; Create project
    (map-set projects project-id
      {
        round-id: round-id,
        owner: tx-sender,
        name: name,
        description: description,
        total-contributions: u0,
        contributor-count: u0,
        is-approved: false,
        matching-amount: u0
      }
    )
    
    ;; Add to round projects
    (map-set round-projects round-id 
      (unwrap-panic (as-max-len? (append round-project-list project-id) u200)))
    
    ;; Add to user projects
    (map-set user-projects tx-sender
      (unwrap-panic (as-max-len? (append user-project-list project-id) u50)))
    
    (var-set project-nonce (+ project-id u1))
    (ok project-id)
  )
)

;; Approve a project (admin only)
(define-public (approve-project (project-id uint))
  (let
    (
      (project (unwrap! (map-get? projects project-id) ERR-NOT-FOUND))
      (round (unwrap! (map-get? funding-rounds (get round-id project)) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get admin round)) ERR-NOT-AUTHORIZED)
    
    (map-set projects project-id
      (merge project { is-approved: true })
    )
    
    (ok true)
  )
)

;; Contribution functions

;; Contribute to a project
(define-public (contribute (project-id uint) (amount uint))
  (let
    (
      (project (unwrap! (map-get? projects project-id) ERR-NOT-FOUND))
      (round (unwrap! (map-get? funding-rounds (get round-id project)) ERR-NOT-FOUND))
      (existing-contribution (get-contribution project-id tx-sender))
      (contributors (get-project-contributors project-id))
      (user-round-total (get-user-round-total tx-sender (get round-id project)))
    )
    (asserts! (get is-approved project) ERR-PROJECT-NOT-APPROVED)
    (asserts! (is-round-active (get round-id project)) ERR-ROUND-NOT-ACTIVE)
    (asserts! (>= amount MIN-CONTRIBUTION) ERR-INVALID-AMOUNT)
    (asserts! (is-none existing-contribution) ERR-ALREADY-CONTRIBUTED)
    
    ;; Transfer contribution
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Record contribution
    (map-set contributions 
      { project-id: project-id, contributor: tx-sender }
      {
        amount: amount,
        contribution-block: burn-block-height
      }
    )
    
    ;; Update project
    (map-set projects project-id
      (merge project {
        total-contributions: (+ (get total-contributions project) amount),
        contributor-count: (+ (get contributor-count project) u1)
      })
    )
    
    ;; Add to contributors list
    (map-set project-contributors project-id
      (unwrap-panic (as-max-len? (append contributors tx-sender) u500)))
    
    ;; Update round total contributions
    (map-set funding-rounds (get round-id project)
      (merge round {
        total-contributions: (+ (get total-contributions round) amount)
      })
    )
    
    ;; Update user's round total
    (map-set user-round-contributions
      { user: tx-sender, round-id: (get round-id project) }
      (+ user-round-total amount)
    )
    
    (ok true)
  )
)

;; Distribution functions

;; Distribute matching funds using quadratic funding
(define-public (distribute-matching (round-id uint) (project-ids (list 200 uint)))
  (let
    (
      (round (unwrap! (map-get? funding-rounds round-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get admin round)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status round) STATUS-ENDED) ERR-ROUND-NOT-ENDED)
    (asserts! (not (get distributed round)) ERR-ALREADY-DISTRIBUTED)
    
    ;; Calculate total QF score for normalization
    (let
      (
        (total-qf-score (fold sum-qf-scores project-ids u0))
      )
      ;; Distribute to each project
      (try! (fold distribute-to-project project-ids (ok { round-id: round-id, total-score: total-qf-score, matching-pool: (get matching-pool round) })))
    )
    
    ;; Mark as distributed
    (map-set funding-rounds round-id
      (merge round { 
        distributed: true,
        status: STATUS-DISTRIBUTED
      })
    )
    
    (ok true)
  )
)

;; Helper to sum QF scores
(define-private (sum-qf-scores (project-id uint) (total uint))
  (+ total (calculate-project-qf-score project-id))
)

;; Helper to distribute to individual project
(define-private (distribute-to-project 
  (project-id uint) 
  (context (response { round-id: uint, total-score: uint, matching-pool: uint } uint)))
  (match context
    ctx
      (let
        (
          (project (unwrap-panic (map-get? projects project-id)))
          (qf-score (calculate-project-qf-score project-id))
          (matching-amount 
            (if (> (get total-score ctx) u0)
              (/ (* (get matching-pool ctx) qf-score) (get total-score ctx))
              u0
            )
          )
          (total-payout (+ (get total-contributions project) matching-amount))
        )
        ;; Update project with matching amount
        (map-set projects project-id
          (merge project { matching-amount: matching-amount })
        )
        
        ;; Transfer total payout to project owner
        (try! (as-contract (stx-transfer? total-payout tx-sender (get owner project))))
        
        (ok ctx)
      )
    error (err error)
  )
)

;; Withdraw matching pool if round is cancelled
(define-public (withdraw-matching-pool (round-id uint))
  (let
    (
      (round (unwrap! (map-get? funding-rounds round-id) ERR-NOT-FOUND))
    )
    (asserts! (is-eq tx-sender (get admin round)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status round) STATUS-PENDING) ERR-ROUND-ACTIVE)
    
    (try! (as-contract (stx-transfer? (get matching-pool round) tx-sender (get admin round))))
    
    (ok true)
  )
)