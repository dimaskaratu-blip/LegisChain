;; title: legal-enforcement
;; version: 1.0.0
;; summary: LegisChain Legal Contract Enforcement Smart Contract
;; description: Automated enforcement system for legal agreements with escrow and milestone tracking

;; Error codes
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-UNAUTHORIZED (err u403))
(define-constant ERR-INVALID-PARAMS (err u400))
(define-constant ERR-CONTRACT-COMPLETED (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-INVALID-STATUS (err u422))
(define-constant ERR-DEADLINE-PASSED (err u410))
(define-constant ERR-MILESTONE-NOT-COMPLETE (err u428))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-BREACH-DETECTED (err u451))

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-CONTRACT-VALUE u1000000) ;; 1 STX minimum
(define-constant PLATFORM-FEE-RATE u25) ;; 0.25% in basis points (25/10000)
(define-constant BREACH-PENALTY-RATE u100) ;; 1% penalty for breaches
(define-constant MAX-MILESTONES u20)
(define-constant MILESTONE-COMPLETION-BUFFER u72) ;; ~12 hours in blocks

;; Status constants
(define-constant STATUS-DRAFT u0)
(define-constant STATUS-ACTIVE u1)
(define-constant STATUS-COMPLETED u2)
(define-constant STATUS-BREACHED u3)
(define-constant STATUS-TERMINATED u4)
(define-constant STATUS-DISPUTED u5)

;; Milestone status constants
(define-constant MILESTONE-PENDING u0)
(define-constant MILESTONE-ACTIVE u1)
(define-constant MILESTONE-COMPLETED u2)
(define-constant MILESTONE-FAILED u3)

;; Data variables
(define-data-var contract-counter uint u0)
(define-data-var milestone-counter uint u0)
(define-data-var breach-counter uint u0)
(define-data-var platform-fees-collected uint u0)

;; Data maps
(define-map legal-contracts uint {
    title: (string-ascii 200),
    description: (string-ascii 500),
    client: principal,
    contractor: principal,
    total-value: uint,
    platform-fee: uint,
    status: uint,
    created-at: uint,
    deadline: uint,
    milestones-count: uint,
    completed-milestones: uint,
    terms-hash: (string-ascii 64),
    auto-release: bool
})

(define-map milestones uint {
    contract-id: uint,
    title: (string-ascii 150),
    description: (string-ascii 400),
    value: uint,
    deadline: uint,
    status: uint,
    completion-evidence: (optional (string-ascii 300)),
    approved-by-client: bool,
    created-at: uint,
    completed-at: (optional uint)
})

(define-map contract-parties {contract-id: uint, party: principal} bool)

(define-map escrow-balances uint uint) ;; contract-id -> total escrowed amount

(define-map milestone-payments uint uint) ;; milestone-id -> escrowed amount

(define-map contract-breaches uint {
    contract-id: uint,
    reported-by: principal,
    breach-type: (string-ascii 100),
    description: (string-ascii 400),
    penalty-amount: uint,
    timestamp: uint,
    resolved: bool
})

(define-map party-signatures {contract-id: uint, party: principal} {
    signed: bool,
    signature-hash: (optional (string-ascii 64)),
    timestamp: uint
})

;; Contract metadata and attachments
(define-map contract-documents uint (list 5 (string-ascii 100)))

;; Public functions

;; Create a new legal contract
(define-public (create-contract (title (string-ascii 200))
                               (description (string-ascii 500))
                               (contractor principal)
                               (total-value uint)
                               (deadline uint)
                               (terms-hash (string-ascii 64))
                               (auto-release bool))
    (let ((contract-id (+ (var-get contract-counter) u1))
          (platform-fee (/ (* total-value PLATFORM-FEE-RATE) u10000)))
        (asserts! (>= total-value MIN-CONTRACT-VALUE) ERR-INVALID-PARAMS)
        (asserts! (not (is-eq tx-sender contractor)) ERR-INVALID-PARAMS)
        (asserts! (> deadline stacks-block-height) ERR-INVALID-PARAMS)
        (map-set legal-contracts contract-id {
            title: title,
            description: description,
            client: tx-sender,
            contractor: contractor,
            total-value: total-value,
            platform-fee: platform-fee,
            status: STATUS-DRAFT,
            created-at: stacks-block-height,
            deadline: deadline,
            milestones-count: u0,
            completed-milestones: u0,
            terms-hash: terms-hash,
            auto-release: auto-release
        })
        (map-set contract-parties {contract-id: contract-id, party: tx-sender} true)
        (map-set contract-parties {contract-id: contract-id, party: contractor} true)
        (var-set contract-counter contract-id)
        (ok contract-id)))

;; Add milestone to contract
(define-public (add-milestone (contract-id uint)
                             (title (string-ascii 150))
                             (description (string-ascii 400))
                             (value uint)
                             (deadline uint))
    (let ((contract (unwrap! (map-get? legal-contracts contract-id) ERR-NOT-FOUND))
          (milestone-id (+ (var-get milestone-counter) u1)))
        (asserts! (is-eq tx-sender (get client contract)) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status contract) STATUS-DRAFT) ERR-INVALID-STATUS)
        (asserts! (< (get milestones-count contract) MAX-MILESTONES) ERR-INVALID-PARAMS)
        (asserts! (> deadline stacks-block-height) ERR-INVALID-PARAMS)
        (asserts! (<= deadline (get deadline contract)) ERR-INVALID-PARAMS)
        (map-set milestones milestone-id {
            contract-id: contract-id,
            title: title,
            description: description,
            value: value,
            deadline: deadline,
            status: MILESTONE-PENDING,
            completion-evidence: none,
            approved-by-client: false,
            created-at: stacks-block-height,
            completed-at: none
        })
        (map-set legal-contracts contract-id (merge contract {
            milestones-count: (+ (get milestones-count contract) u1)
        }))
        (var-set milestone-counter milestone-id)
        (ok milestone-id)))

;; Deposit funds to contract escrow
(define-public (deposit-funds (contract-id uint) (amount uint))
    (let ((contract (unwrap! (map-get? legal-contracts contract-id) ERR-NOT-FOUND))
          (current-escrow (default-to u0 (map-get? escrow-balances contract-id))))
        (asserts! (is-eq tx-sender (get client contract)) ERR-UNAUTHORIZED)
        (asserts! (>= amount u1) ERR-INVALID-PARAMS)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set escrow-balances contract-id (+ current-escrow amount))
        (ok (+ current-escrow amount))))

;; Activate contract after all parties sign
(define-public (sign-contract (contract-id uint) (signature-hash (string-ascii 64)))
    (let ((contract (unwrap! (map-get? legal-contracts contract-id) ERR-NOT-FOUND)))
        (asserts! (default-to false (map-get? contract-parties {contract-id: contract-id, party: tx-sender})) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status contract) STATUS-DRAFT) ERR-INVALID-STATUS)
        (map-set party-signatures {contract-id: contract-id, party: tx-sender} {
            signed: true,
            signature-hash: (some signature-hash),
            timestamp: stacks-block-height
        })
        ;; Check if both parties have signed
        (let ((client-signed (default-to {signed: false, signature-hash: none, timestamp: u0}
                                        (map-get? party-signatures {contract-id: contract-id, party: (get client contract)})))
              (contractor-signed (default-to {signed: false, signature-hash: none, timestamp: u0}
                                            (map-get? party-signatures {contract-id: contract-id, party: (get contractor contract)}))))
            (if (and (get signed client-signed) (get signed contractor-signed))
                (begin
                    (map-set legal-contracts contract-id (merge contract {status: STATUS-ACTIVE}))
                    (ok "Contract activated"))
                (ok "Signature recorded")))))

;; Mark milestone as complete
(define-public (mark-milestone-complete (milestone-id uint) (evidence (string-ascii 300)))
    (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR-NOT-FOUND))
          (contract (unwrap! (map-get? legal-contracts (get contract-id milestone)) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender (get contractor contract)) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status milestone) MILESTONE-ACTIVE) ERR-INVALID-STATUS)
        (asserts! (<= stacks-block-height (+ (get deadline milestone) MILESTONE-COMPLETION-BUFFER)) ERR-DEADLINE-PASSED)
        (map-set milestones milestone-id (merge milestone {
            status: MILESTONE-COMPLETED,
            completion-evidence: (some evidence),
            completed-at: (some stacks-block-height)
        }))
        (ok true)))

;; Client approves milestone completion
(define-public (approve-milestone (milestone-id uint))
    (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR-NOT-FOUND))
          (contract (unwrap! (map-get? legal-contracts (get contract-id milestone)) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender (get client contract)) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status milestone) MILESTONE-COMPLETED) ERR-MILESTONE-NOT-COMPLETE)
        (map-set milestones milestone-id (merge milestone {approved-by-client: true}))
        ;; Update contract progress
        (let ((new-completed-count (+ (get completed-milestones contract) u1)))
            (map-set legal-contracts (get contract-id milestone) (merge contract {
                completed-milestones: new-completed-count
            }))
            ;; Check if contract is fully completed
            (if (is-eq new-completed-count (get milestones-count contract))
                (map-set legal-contracts (get contract-id milestone) (merge contract {status: STATUS-COMPLETED}))
                true))
        (ok true)))

;; Release payment for completed milestone
(define-public (release-payment (milestone-id uint))
    (let ((milestone (unwrap! (map-get? milestones milestone-id) ERR-NOT-FOUND))
          (contract (unwrap! (map-get? legal-contracts (get contract-id milestone)) ERR-NOT-FOUND))
          (escrow-amount (unwrap! (map-get? escrow-balances (get contract-id milestone)) ERR-INSUFFICIENT-FUNDS)))
        (asserts! (or (is-eq tx-sender (get client contract)) (get auto-release contract)) ERR-UNAUTHORIZED)
        (asserts! (get approved-by-client milestone) ERR-MILESTONE-NOT-COMPLETE)
        (asserts! (>= escrow-amount (get value milestone)) ERR-INSUFFICIENT-FUNDS)
        (try! (as-contract (stx-transfer? (get value milestone) tx-sender (get contractor contract))))
        (map-set escrow-balances (get contract-id milestone) (- escrow-amount (get value milestone)))
        (ok (get value milestone))))

;; Report contract breach
(define-public (report-breach (contract-id uint)
                             (breach-type (string-ascii 100))
                             (description (string-ascii 400)))
    (let ((contract (unwrap! (map-get? legal-contracts contract-id) ERR-NOT-FOUND))
          (breach-id (+ (var-get breach-counter) u1))
          (penalty (* (get total-value contract) BREACH-PENALTY-RATE (/ u1 u10000))))
        (asserts! (default-to false (map-get? contract-parties {contract-id: contract-id, party: tx-sender})) ERR-UNAUTHORIZED)
        (asserts! (is-eq (get status contract) STATUS-ACTIVE) ERR-INVALID-STATUS)
        (map-set contract-breaches breach-id {
            contract-id: contract-id,
            reported-by: tx-sender,
            breach-type: breach-type,
            description: description,
            penalty-amount: penalty,
            timestamp: stacks-block-height,
            resolved: false
        })
        (map-set legal-contracts contract-id (merge contract {status: STATUS-BREACHED}))
        (var-set breach-counter breach-id)
        (ok breach-id)))

;; Terminate contract (mutual agreement)
(define-public (terminate-contract (contract-id uint) (reason (string-ascii 200)))
    (let ((contract (unwrap! (map-get? legal-contracts contract-id) ERR-NOT-FOUND)))
        (asserts! (is-eq tx-sender (get client contract)) ERR-UNAUTHORIZED)
        (asserts! (not (is-eq (get status contract) STATUS-COMPLETED)) ERR-CONTRACT-COMPLETED)
        (map-set legal-contracts contract-id (merge contract {status: STATUS-TERMINATED}))
        ;; Return remaining escrow to client
        (let ((remaining-escrow (default-to u0 (map-get? escrow-balances contract-id))))
            (if (> remaining-escrow u0)
                (begin
                    (try! (as-contract (stx-transfer? remaining-escrow tx-sender (get client contract))))
                    (map-delete escrow-balances contract-id))
                true))
        (ok true)))

;; Read-only functions

;; Get contract details
(define-read-only (get-contract (contract-id uint))
    (map-get? legal-contracts contract-id))

;; Get milestone details
(define-read-only (get-milestone (milestone-id uint))
    (map-get? milestones milestone-id))

;; Get contract escrow balance
(define-read-only (get-escrow-balance (contract-id uint))
    (default-to u0 (map-get? escrow-balances contract-id)))

;; Get breach details
(define-read-only (get-breach (breach-id uint))
    (map-get? contract-breaches breach-id))

;; Check if user is party to contract
(define-read-only (is-contract-party (contract-id uint) (user principal))
    (default-to false (map-get? contract-parties {contract-id: contract-id, party: user})))

;; Get signature status
(define-read-only (get-signature-status (contract-id uint) (party principal))
    (map-get? party-signatures {contract-id: contract-id, party: party}))

;; Get contract progress percentage
(define-read-only (get-contract-progress (contract-id uint))
    (match (map-get? legal-contracts contract-id)
        contract (if (> (get milestones-count contract) u0)
                    (/ (* (get completed-milestones contract) u100) (get milestones-count contract))
                    u0)
        u0))

;; Get platform statistics
(define-read-only (get-platform-stats)
    {
        total-contracts: (var-get contract-counter),
        total-milestones: (var-get milestone-counter),
        total-breaches: (var-get breach-counter),
        platform-fees-collected: (var-get platform-fees-collected)
    })

;; Private helper functions
(define-private (calculate-platform-fee (amount uint))
    (/ (* amount PLATFORM-FEE-RATE) u10000))

(define-private (is-deadline-passed (deadline uint))
    (> stacks-block-height deadline))
