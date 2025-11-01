;; title: disbursement-escrow
;; version: 1.0.0
;; summary: Multi-sig controlled relief disbursement with KYC allowlists
;; description: Ensures secure, compliant fund distribution with transparent tracking

;; traits
;;

;; token definitions
;;

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-unauthorized (err u301))
(define-constant err-not-kyc-verified (err u302))
(define-constant err-insufficient-funds (err u303))
(define-constant err-invalid-amount (err u304))
(define-constant err-already-disbursed (err u305))
(define-constant err-insufficient-signatures (err u306))
(define-constant err-already-signed (err u307))
(define-constant err-request-not-found (err u308))
(define-constant err-not-emergency (err u309))

;; Multi-sig requirements
(define-constant required-signatures u3)
(define-constant max-signers u5)

;; Disbursement limits
(define-constant standard-limit u100000000) ;; 100M microSTX
(define-constant emergency-limit u500000000) ;; 500M microSTX

;; data vars
(define-data-var total-disbursed uint u0)
(define-data-var total-beneficiaries uint u0)
(define-data-var disbursement-nonce uint u0)
(define-data-var emergency-mode bool false)

;; data maps

;; Authorized signers for multi-sig
(define-map authorized-signers principal bool)
(define-map signer-metadata
  principal
  { name: (string-ascii 50), added-at: uint, active: bool }
)

;; KYC verified beneficiaries
(define-map kyc-verified-beneficiaries
  principal
  {
    verified: bool,
    verified-at: uint,
    verification-authority: principal,
    country: (string-ascii 3),
    risk-level: uint
  }
)

;; Disbursement requests
(define-map disbursement-requests
  uint
  {
    beneficiary: principal,
    amount: uint,
    reason: (string-ascii 200),
    requested-by: principal,
    requested-at: uint,
    signatures: (list 5 principal),
    signature-count: uint,
    approved: bool,
    disbursed: bool,
    emergency: bool
  }
)

;; Disbursement history
(define-map disbursement-history
  uint
  {
    beneficiary: principal,
    amount: uint,
    disbursed-at: uint,
    transaction-id: (string-ascii 100),
    event-reference: uint
  }
)

;; Beneficiary disbursement totals
(define-map beneficiary-totals
  principal
  { total-received: uint, disbursement-count: uint, last-disbursement: uint }
)

;; Emergency declarations
(define-map emergency-declarations
  uint
  { declared-at: uint, declared-by: principal, reason: (string-ascii 200), active: bool }
)

;; public functions

;; Signer management
(define-public (add-signer (signer principal) (name (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-signers signer true)
    (map-set signer-metadata signer
      { name: name, added-at: stacks-block-height, active: true }
    )
    (ok true)
  )
)

(define-public (remove-signer (signer principal))
  (let
    (
      (metadata (unwrap! (map-get? signer-metadata signer) err-unauthorized))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-signers signer false)
    (map-set signer-metadata signer (merge metadata { active: false }))
    (ok true)
  )
)

;; KYC management
(define-public (verify-beneficiary 
  (beneficiary principal)
  (country (string-ascii 3))
  (risk-level uint)
)
  (begin
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (map-set kyc-verified-beneficiaries beneficiary
      {
        verified: true,
        verified-at: stacks-block-height,
        verification-authority: tx-sender,
        country: country,
        risk-level: risk-level
      }
    )
    (var-set total-beneficiaries (+ (var-get total-beneficiaries) u1))
    (ok true)
  )
)

(define-public (revoke-beneficiary-kyc (beneficiary principal))
  (let
    (
      (kyc-data (unwrap! (map-get? kyc-verified-beneficiaries beneficiary) err-not-kyc-verified))
    )
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (map-set kyc-verified-beneficiaries beneficiary (merge kyc-data { verified: false }))
    (ok true)
  )
)

;; Disbursement request
(define-public (request-disbursement
  (beneficiary principal)
  (amount uint)
  (reason (string-ascii 200))
  (is-emergency bool)
)
  (let
    (
      (request-id (increment-disbursement-nonce))
    )
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (asserts! (is-kyc-verified beneficiary) err-not-kyc-verified)
    (asserts! (> amount u0) err-invalid-amount)
    
    (map-set disbursement-requests request-id
      {
        beneficiary: beneficiary,
        amount: amount,
        reason: reason,
        requested-by: tx-sender,
        requested-at: stacks-block-height,
        signatures: (list tx-sender),
        signature-count: u1,
        approved: false,
        disbursed: false,
        emergency: is-emergency
      }
    )
    
    (ok request-id)
  )
)

;; Sign disbursement request
(define-public (sign-disbursement (request-id uint))
  (let
    (
      (request (unwrap! (map-get? disbursement-requests request-id) err-request-not-found))
      (current-signatures (get signatures request))
      (new-signature-count (+ (get signature-count request) u1))
    )
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (asserts! (not (get disbursed request)) err-already-disbursed)
    (asserts! (is-none (index-of current-signatures tx-sender)) err-already-signed)
    
    (let
      (
        (updated-signatures (unwrap-panic (as-max-len? (append current-signatures tx-sender) u5)))
        (is-approved (>= new-signature-count required-signatures))
      )
      (map-set disbursement-requests request-id
        (merge request {
          signatures: updated-signatures,
          signature-count: new-signature-count,
          approved: is-approved
        })
      )
      
      (ok { signatures: new-signature-count, approved: is-approved })
    )
  )
)

;; Execute disbursement
(define-public (execute-disbursement (request-id uint))
  (let
    (
      (request (unwrap! (map-get? disbursement-requests request-id) err-request-not-found))
      (beneficiary (get beneficiary request))
      (amount (get amount request))
    )
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (asserts! (get approved request) err-insufficient-signatures)
    (asserts! (not (get disbursed request)) err-already-disbursed)
    
    ;; Record disbursement
    (map-set disbursement-history request-id
      {
        beneficiary: beneficiary,
        amount: amount,
        disbursed-at: stacks-block-height,
        transaction-id: "",
        event-reference: u0
      }
    )
    
    ;; Update request status
    (map-set disbursement-requests request-id
      (merge request { disbursed: true })
    )
    
    ;; Update totals
    (update-beneficiary-totals beneficiary amount)
    (var-set total-disbursed (+ (var-get total-disbursed) amount))
    
    ;; In production, transfer funds to beneficiary
    (ok amount)
  )
)

;; Emergency mode
(define-public (declare-emergency (reason (string-ascii 200)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-mode true)
    (map-set emergency-declarations u0
      { declared-at: stacks-block-height, declared-by: tx-sender, reason: reason, active: true }
    )
    (ok true)
  )
)

(define-public (end-emergency)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set emergency-mode false)
    (ok true)
  )
)

;; Emergency disbursement (reduced signature requirement)
(define-public (emergency-disbursement
  (beneficiary principal)
  (amount uint)
  (reason (string-ascii 200))
)
  (begin
    (asserts! (var-get emergency-mode) err-not-emergency)
    (asserts! (is-authorized-signer tx-sender) err-unauthorized)
    (asserts! (is-kyc-verified beneficiary) err-not-kyc-verified)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount emergency-limit) err-invalid-amount)
    
    (let
      (
        (disbursement-id (increment-disbursement-nonce))
      )
      ;; Record emergency disbursement
      (map-set disbursement-history disbursement-id
        {
          beneficiary: beneficiary,
          amount: amount,
          disbursed-at: stacks-block-height,
          transaction-id: "",
          event-reference: u0
        }
      )
      
      (update-beneficiary-totals beneficiary amount)
      (var-set total-disbursed (+ (var-get total-disbursed) amount))
      
      (ok disbursement-id)
    )
  )
)

;; read only functions

(define-read-only (is-authorized-signer (signer principal))
  (default-to false (map-get? authorized-signers signer))
)

(define-read-only (is-kyc-verified (beneficiary principal))
  (match (map-get? kyc-verified-beneficiaries beneficiary)
    kyc-data (get verified kyc-data)
    false
  )
)

(define-read-only (get-beneficiary-kyc (beneficiary principal))
  (map-get? kyc-verified-beneficiaries beneficiary)
)

(define-read-only (get-disbursement-request (request-id uint))
  (map-get? disbursement-requests request-id)
)

(define-read-only (get-disbursement-history (disbursement-id uint))
  (map-get? disbursement-history disbursement-id)
)

(define-read-only (get-beneficiary-totals (beneficiary principal))
  (map-get? beneficiary-totals beneficiary)
)

(define-read-only (get-total-disbursed)
  (var-get total-disbursed)
)

(define-read-only (get-total-beneficiaries)
  (var-get total-beneficiaries)
)

(define-read-only (is-emergency-mode)
  (var-get emergency-mode)
)

(define-read-only (get-signer-metadata (signer principal))
  (map-get? signer-metadata signer)
)

;; private functions

(define-private (increment-disbursement-nonce)
  (let ((current-nonce (var-get disbursement-nonce)))
    (var-set disbursement-nonce (+ current-nonce u1))
    current-nonce
  )
)

(define-private (update-beneficiary-totals (beneficiary principal) (amount uint))
  (let
    (
      (current-totals (default-to
        { total-received: u0, disbursement-count: u0, last-disbursement: u0 }
        (map-get? beneficiary-totals beneficiary)
      ))
    )
    (map-set beneficiary-totals beneficiary
      {
        total-received: (+ (get total-received current-totals) amount),
        disbursement-count: (+ (get disbursement-count current-totals) u1),
        last-disbursement: stacks-block-height
      }
    )
  )
)

