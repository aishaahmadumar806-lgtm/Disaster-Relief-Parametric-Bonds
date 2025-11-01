;; title: bond-issuance
;; version: 1.0.0
;; summary: Tranche structure, coupons, and redemption terms
;; description: Manages catastrophe bond lifecycle with multiple risk tiers

;; traits
;;

;; token definitions
;;

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-bond-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-insufficient-funds (err u203))
(define-constant err-bond-not-active (err u204))
(define-constant err-bond-matured (err u205))
(define-constant err-invalid-tranche (err u206))
(define-constant err-already-redeemed (err u207))
(define-constant err-premature-redemption (err u208))

;; Tranche types
(define-constant tranche-senior u1)
(define-constant tranche-mezzanine u2)
(define-constant tranche-junior u3)

;; Yield rates (basis points)
(define-constant senior-yield u500) ;; 5%
(define-constant mezzanine-yield u800) ;; 8%
(define-constant junior-yield u1200) ;; 12%

;; Bond parameters
(define-constant blocks-per-year u52560) ;; ~10 min blocks
(define-constant coupon-frequency u4380) ;; quarterly (~1 month)
(define-constant default-maturity-blocks u157680) ;; ~3 years

;; data vars
(define-data-var bond-nonce uint u0)
(define-data-var total-bonds-issued uint u0)
(define-data-var total-principal-outstanding uint u0)

;; data maps

;; Bond details
(define-map bonds
  uint
  {
    issuer: principal,
    bondholder: principal,
    principal-amount: uint,
    tranche: uint,
    yield-rate: uint,
    issue-block: uint,
    maturity-block: uint,
    last-coupon-block: uint,
    coupons-paid: uint,
    active: bool,
    triggered: bool,
    redeemed: bool
  }
)

;; Tranche statistics
(define-map tranche-stats
  uint
  {
    total-issued: uint,
    total-outstanding: uint,
    total-holders: uint,
    avg-yield: uint
  }
)

;; Bondholder positions
(define-map bondholder-positions
  { holder: principal, tranche: uint }
  { bond-ids: (list 100 uint), total-principal: uint }
)

;; Coupon payment history
(define-map coupon-history
  { bond-id: uint, payment-number: uint }
  { amount: uint, paid-at-block: uint, paid: bool }
)

;; Redemption records
(define-map redemptions
  uint
  { redeemed-at: uint, final-amount: uint, reason: (string-ascii 50) }
)

;; public functions

;; Issue new bond
(define-public (issue-bond (principal-amount uint) (tranche uint) (maturity-blocks uint))
  (let
    (
      (bond-id (increment-bond-nonce))
      (yield-rate (get-tranche-yield tranche))
    )
    (asserts! (> principal-amount u0) err-insufficient-funds)
    (asserts! (<= tranche tranche-junior) err-invalid-tranche)
    (asserts! (>= tranche tranche-senior) err-invalid-tranche)
    
    (map-set bonds bond-id
      {
        issuer: contract-owner,
        bondholder: tx-sender,
        principal-amount: principal-amount,
        tranche: tranche,
        yield-rate: yield-rate,
        issue-block: stacks-block-height,
        maturity-block: (+ stacks-block-height maturity-blocks),
        last-coupon-block: stacks-block-height,
        coupons-paid: u0,
        active: true,
        triggered: false,
        redeemed: false
      }
    )
    
    (update-tranche-stats tranche principal-amount true)
    (var-set total-bonds-issued (+ (var-get total-bonds-issued) u1))
    (var-set total-principal-outstanding (+ (var-get total-principal-outstanding) principal-amount))
    
    (ok bond-id)
  )
)

;; Pay coupon
(define-public (pay-coupon (bond-id uint))
  (let
    (
      (bond (unwrap! (map-get? bonds bond-id) err-bond-not-found))
      (blocks-since-last (- stacks-block-height (get last-coupon-block bond)))
      (coupon-amount (calculate-coupon-amount (get principal-amount bond) (get yield-rate bond)))
      (payment-number (+ (get coupons-paid bond) u1))
    )
    (asserts! (get active bond) err-bond-not-active)
    (asserts! (>= blocks-since-last coupon-frequency) err-premature-redemption)
    (asserts! (< stacks-block-height (get maturity-block bond)) err-bond-matured)
    
    ;; Record coupon payment
    (map-set coupon-history
      { bond-id: bond-id, payment-number: payment-number }
      { amount: coupon-amount, paid-at-block: stacks-block-height, paid: true }
    )
    
    ;; Update bond
    (map-set bonds bond-id
      (merge bond {
        last-coupon-block: stacks-block-height,
        coupons-paid: payment-number
      })
    )
    
    ;; In production, transfer coupon amount to bondholder
    (ok coupon-amount)
  )
)

;; Redeem at maturity
(define-public (redeem-bond (bond-id uint))
  (let
    (
      (bond (unwrap! (map-get? bonds bond-id) err-bond-not-found))
      (bondholder (get bondholder bond))
    )
    (asserts! (or (is-eq tx-sender bondholder) (is-eq tx-sender contract-owner)) err-unauthorized)
    (asserts! (get active bond) err-bond-not-active)
    (asserts! (not (get redeemed bond)) err-already-redeemed)
    (asserts! (>= stacks-block-height (get maturity-block bond)) err-premature-redemption)
    
    ;; Record redemption
    (map-set redemptions bond-id
      {
        redeemed-at: stacks-block-height,
        final-amount: (get principal-amount bond),
        reason: "maturity"
      }
    )
    
    ;; Update bond status
    (map-set bonds bond-id
      (merge bond { active: false, redeemed: true })
    )
    
    (update-tranche-stats (get tranche bond) (get principal-amount bond) false)
    (var-set total-principal-outstanding (- (var-get total-principal-outstanding) (get principal-amount bond)))
    
    (ok (get principal-amount bond))
  )
)

;; Trigger early redemption (disaster event)
(define-public (trigger-bond-redemption (bond-id uint) (payout-percentage uint))
  (let
    (
      (bond (unwrap! (map-get? bonds bond-id) err-bond-not-found))
      (payout-amount (/ (* (get principal-amount bond) payout-percentage) u100))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active bond) err-bond-not-active)
    (asserts! (not (get triggered bond)) err-already-redeemed)
    
    ;; Record triggered redemption
    (map-set redemptions bond-id
      {
        redeemed-at: stacks-block-height,
        final-amount: payout-amount,
        reason: "disaster-triggered"
      }
    )
    
    ;; Update bond status
    (map-set bonds bond-id
      (merge bond { 
        active: false, 
        triggered: true,
        redeemed: true 
      })
    )
    
    (update-tranche-stats (get tranche bond) (get principal-amount bond) false)
    (var-set total-principal-outstanding (- (var-get total-principal-outstanding) (get principal-amount bond)))
    
    (ok payout-amount)
  )
)

;; Transfer bond ownership
(define-public (transfer-bond (bond-id uint) (new-holder principal))
  (let
    (
      (bond (unwrap! (map-get? bonds bond-id) err-bond-not-found))
    )
    (asserts! (is-eq tx-sender (get bondholder bond)) err-unauthorized)
    (asserts! (get active bond) err-bond-not-active)
    
    (map-set bonds bond-id (merge bond { bondholder: new-holder }))
    (ok true)
  )
)

;; read only functions

(define-read-only (get-bond (bond-id uint))
  (map-get? bonds bond-id)
)

(define-read-only (get-tranche-statistics (tranche uint))
  (map-get? tranche-stats tranche)
)

(define-read-only (get-bondholder-position (holder principal) (tranche uint))
  (map-get? bondholder-positions { holder: holder, tranche: tranche })
)

(define-read-only (get-coupon-payment (bond-id uint) (payment-number uint))
  (map-get? coupon-history { bond-id: bond-id, payment-number: payment-number })
)

(define-read-only (get-redemption-details (bond-id uint))
  (map-get? redemptions bond-id)
)

(define-read-only (get-total-bonds-issued)
  (var-get total-bonds-issued)
)

(define-read-only (get-total-principal-outstanding)
  (var-get total-principal-outstanding)
)

(define-read-only (calculate-expected-return (principal-amount uint) (tranche uint) (holding-blocks uint))
  (let
    (
      (yield-rate (get-tranche-yield tranche))
      (years (/ holding-blocks blocks-per-year))
    )
    (+ principal-amount (/ (* principal-amount (* yield-rate years)) u10000))
  )
)

;; private functions

(define-private (increment-bond-nonce)
  (let ((current-nonce (var-get bond-nonce)))
    (var-set bond-nonce (+ current-nonce u1))
    current-nonce
  )
)

(define-private (get-tranche-yield (tranche uint))
  (if (is-eq tranche tranche-senior)
    senior-yield
    (if (is-eq tranche tranche-mezzanine)
      mezzanine-yield
      junior-yield
    )
  )
)

(define-private (calculate-coupon-amount (principal uint) (yield-rate uint))
  (/ (* principal yield-rate) u40000) ;; quarterly payment (divide annual by 4)
)

(define-private (update-tranche-stats (tranche uint) (amount uint) (is-issue bool))
  (let
    (
      (current-stats (default-to 
        { total-issued: u0, total-outstanding: u0, total-holders: u0, avg-yield: u0 }
        (map-get? tranche-stats tranche)
      ))
    )
    (if is-issue
      (map-set tranche-stats tranche
        {
          total-issued: (+ (get total-issued current-stats) amount),
          total-outstanding: (+ (get total-outstanding current-stats) amount),
          total-holders: (+ (get total-holders current-stats) u1),
          avg-yield: (get-tranche-yield tranche)
        }
      )
      (map-set tranche-stats tranche
        {
          total-issued: (get total-issued current-stats),
          total-outstanding: (- (get total-outstanding current-stats) amount),
          total-holders: (get total-holders current-stats),
          avg-yield: (get avg-yield current-stats)
        }
      )
    )
  )
)

