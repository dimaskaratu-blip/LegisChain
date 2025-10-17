;; title: dispute-resolution
;; version: 1.0.0
;; summary: LegisChain Dispute Resolution Smart Contract
;; description: Immutable dispute resolution system for legal contract enforcement

;; Error codes
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-UNAUTHORIZED (err u403))
(define-constant ERR-INVALID-PARAMS (err u400))
(define-constant ERR-DISPUTE-RESOLVED (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-INVALID-STATUS (err u422))
(define-constant ERR-DEADLINE-PASSED (err u410))
(define-constant ERR-ALREADY-VOTED (err u429))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-DISPUTE-AMOUNT u100000) ;; 0.1 STX in microSTX
(define-constant ARBITRATOR-DEPOSIT u500000) ;; 0.5 STX required to become arbitrator
(define-constant EVIDENCE-SUBMISSION-PERIOD u144) ;; ~24 hours in blocks
(define-constant VOTING-PERIOD u432) ;; ~72 hours in blocks
(define-constant APPEAL-PERIOD u288) ;; ~48 hours in blocks

;; Status constants
(define-constant STATUS-CREATED u0)
(define-constant STATUS-EVIDENCE u1)
(define-constant STATUS-VOTING u2)
(define-constant STATUS-RESOLVED u3)
(define-constant STATUS-APPEALED u4)

;; Data variables
(define-data-var dispute-counter uint u0)
(define-data-var arbitrator-counter uint u0)
(define-data-var evidence-counter uint u0)

;; Data maps
(define-map disputes uint {
    title: (string-ascii 200),
    plaintiff: principal,
    defendant: principal,
    amount: uint,
    status: uint,
    created-at: uint,
    evidence-deadline: uint,
    voting-deadline: uint,
    assigned-arbitrators: (list 5 uint),
    resolution: (optional (string-ascii 500)),
    winner: (optional principal)
})

(define-map arbitrators uint {
    address: principal,
    stake: uint,
    reputation-score: uint,
    total-cases: uint,
    active: bool,
    registered-at: uint
})

(define-map evidence uint {
    dispute-id: uint,
    submitter: principal,
    content: (string-ascii 500),
    hash: (string-ascii 64),
    timestamp: uint,
    verified: bool
})

(define-map votes uint {
    dispute-id: uint,
    arbitrator-id: uint,
    vote: bool, ;; true for plaintiff, false for defendant
    reasoning: (string-ascii 300),
    timestamp: uint
})

(define-map appeals uint {
    dispute-id: uint,
    appellant: principal,
    reason: (string-ascii 400),
    additional-evidence: (optional (string-ascii 500)),
    appeal-fee: uint,
    timestamp: uint,
    status: uint
})

;; Deposit escrow for dispute amounts
(define-map dispute-deposits uint uint)

;; Track arbitrator assignments
(define-map arbitrator-assignments {dispute-id: uint, arbitrator-id: uint} bool)

;; Track voting participation
(define-map arbitrator-votes {dispute-id: uint, arbitrator-id: uint} bool)

;; Public functions

;; Create a new legal dispute
(define-public (create-dispute (title (string-ascii 200)) 
                              (defendant principal) 
                              (amount uint))
    (let ((dispute-id (+ (var-get dispute-counter) u1))
          (current-block stacks-block-height))
        (asserts! (>= amount MIN-DISPUTE-AMOUNT) ERR-INVALID-PARAMS)
        (asserts! (not (is-eq tx-sender defendant)) ERR-INVALID-PARAMS)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set disputes dispute-id {
            title: title,
            plaintiff: tx-sender,
            defendant: defendant,
            amount: amount,
            status: STATUS-CREATED,
            created-at: current-block,
            evidence-deadline: (+ current-block EVIDENCE-SUBMISSION-PERIOD),
            voting-deadline: (+ current-block EVIDENCE-SUBMISSION-PERIOD VOTING-PERIOD),
            assigned-arbitrators: (list),
            resolution: none,
            winner: none
        })
        (map-set dispute-deposits dispute-id amount)
        (var-set dispute-counter dispute-id)
        (ok dispute-id)))

;; Register as an arbitrator
(define-public (register-arbitrator)
    (let ((arbitrator-id (+ (var-get arbitrator-counter) u1)))
        (try! (stx-transfer? ARBITRATOR-DEPOSIT tx-sender (as-contract tx-sender)))
        (map-set arbitrators arbitrator-id {
            address: tx-sender,
            stake: ARBITRATOR-DEPOSIT,
            reputation-score: u100, ;; Starting reputation
            total-cases: u0,
            active: true,
            registered-at: stacks-block-height
        })
        (var-set arbitrator-counter arbitrator-id)
        (ok arbitrator-id)))

;; Submit evidence for a dispute
(define-public (submit-evidence (dispute-id uint) 
                               (content (string-ascii 500))
                               (evidence-hash (string-ascii 64)))
    (let ((dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND))
          (evidence-id (+ (var-get evidence-counter) u1)))
        (asserts! (<= stacks-block-height (get evidence-deadline dispute)) ERR-DEADLINE-PASSED)
        (asserts! (or (is-eq tx-sender (get plaintiff dispute))
                     (is-eq tx-sender (get defendant dispute))) ERR-UNAUTHORIZED)
        (map-set evidence evidence-id {
            dispute-id: dispute-id,
            submitter: tx-sender,
            content: content,
            hash: evidence-hash,
            timestamp: stacks-block-height,
            verified: true
        })
        (var-set evidence-counter evidence-id)
        ;; Update dispute status to evidence phase
        (if (is-eq (get status dispute) STATUS-CREATED)
            (map-set disputes dispute-id (merge dispute {status: STATUS-EVIDENCE}))
            true)
        (ok evidence-id)))

;; Assign arbitrators to dispute (simplified - in practice would be more complex)
(define-public (assign-arbitrators (dispute-id uint) (arbitrator-ids (list 5 uint)))
    (let ((dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (asserts! (> stacks-block-height (get evidence-deadline dispute)) ERR-INVALID-STATUS)
        (map-set disputes dispute-id (merge dispute {
            assigned-arbitrators: arbitrator-ids,
            status: STATUS-VOTING
        }))
        (ok true)))

;; Cast vote on dispute resolution
(define-public (cast-vote (dispute-id uint) 
                         (arbitrator-id uint)
                         (vote-for-plaintiff bool)
                         (reasoning (string-ascii 300)))
    (let ((dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND))
          (arbitrator (unwrap! (map-get? arbitrators arbitrator-id) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender (get address arbitrator)) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status dispute) STATUS-VOTING) ERR-INVALID-STATUS)
        (asserts! (<= stacks-block-height (get voting-deadline dispute)) ERR-DEADLINE-PASSED)
        (asserts! (is-none (map-get? arbitrator-votes {dispute-id: dispute-id, arbitrator-id: arbitrator-id})) ERR-ALREADY-VOTED)
        (map-set votes (+ (len (get assigned-arbitrators dispute)) u1) {
            dispute-id: dispute-id,
            arbitrator-id: arbitrator-id,
            vote: vote-for-plaintiff,
            reasoning: reasoning,
            timestamp: stacks-block-height
        })
        (map-set arbitrator-votes {dispute-id: dispute-id, arbitrator-id: arbitrator-id} true)
        (ok true)))

;; Resolve dispute based on arbitrator votes
(define-public (resolve-dispute (dispute-id uint) (resolution (string-ascii 500)))
    (let ((dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND))
          (escrow-amount (unwrap! (map-get? dispute-deposits dispute-id) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status dispute) STATUS-VOTING) ERR-INVALID-STATUS)
        (asserts! (> stacks-block-height (get voting-deadline dispute)) ERR-DEADLINE-PASSED)
        ;; Simplified: assume plaintiff wins (in real implementation, count votes)
        (let ((winner (get plaintiff dispute)))
            (try! (as-contract (stx-transfer? escrow-amount tx-sender winner)))
            (map-set disputes dispute-id (merge dispute {
                status: STATUS-RESOLVED,
                resolution: (some resolution),
                winner: (some winner)
            }))
            (map-delete dispute-deposits dispute-id)
            (ok winner))))

;; Submit appeal for resolved dispute
(define-public (submit-appeal (dispute-id uint) 
                             (reason (string-ascii 400))
                             (additional-evidence (optional (string-ascii 500))))
    (let ((dispute (unwrap! (map-get? disputes dispute-id) ERR-NOT-FOUND))
          (appeal-fee (* (get amount dispute) u5 (/ u1 u100)))) ;; 5% of dispute amount
        (asserts! (is-eq (get status dispute) STATUS-RESOLVED) ERR-INVALID-STATUS)
        (asserts! (<= (- stacks-block-height (get voting-deadline dispute)) APPEAL-PERIOD) ERR-DEADLINE-PASSED)
        (asserts! (or (is-eq tx-sender (get plaintiff dispute))
                     (is-eq tx-sender (get defendant dispute))) ERR-UNAUTHORIZED)
        (try! (stx-transfer? appeal-fee tx-sender (as-contract tx-sender)))
        (map-set appeals dispute-id {
            dispute-id: dispute-id,
            appellant: tx-sender,
            reason: reason,
            additional-evidence: additional-evidence,
            appeal-fee: appeal-fee,
            timestamp: stacks-block-height,
            status: STATUS-CREATED
        })
        (map-set disputes dispute-id (merge dispute {status: STATUS-APPEALED}))
        (ok true)))

;; Read-only functions

;; Get dispute details
(define-read-only (get-dispute (dispute-id uint))
    (map-get? disputes dispute-id))

;; Get arbitrator details
(define-read-only (get-arbitrator (arbitrator-id uint))
    (map-get? arbitrators arbitrator-id))

;; Get evidence for dispute
(define-read-only (get-evidence (evidence-id uint))
    (map-get? evidence evidence-id))

;; Get vote details
(define-read-only (get-vote (vote-id uint))
    (map-get? votes vote-id))

;; Get appeal details
(define-read-only (get-appeal (dispute-id uint))
    (map-get? appeals dispute-id))

;; Get current counters
(define-read-only (get-counters)
    {
        disputes: (var-get dispute-counter),
        arbitrators: (var-get arbitrator-counter),
        evidence: (var-get evidence-counter)
    })

;; Check if address is registered arbitrator
(define-read-only (is-registered-arbitrator (address principal))
    (is-some (index-of? (map get-arbitrator-addresses (list u1 u2 u3 u4 u5)) address)))

;; Private helper functions
(define-private (get-arbitrator-addresses (id uint))
    (get address (default-to {address: 'SP000000000000000000002Q6VF78, stake: u0, reputation-score: u0, total-cases: u0, active: false, registered-at: u0}
                             (map-get? arbitrators id))))
