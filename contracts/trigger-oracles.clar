;; title: trigger-oracles
;; version: 1.0.0
;; summary: Hurricane, earthquake, wildfire parametric triggers
;; description: Authorized oracles submit verified disaster data to trigger bond payouts

;; traits
;;

;; token definitions
;;

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-unauthorized-oracle (err u101))
(define-constant err-invalid-parameters (err u102))
(define-constant err-event-already-exists (err u103))
(define-constant err-event-not-found (err u104))
(define-constant err-threshold-not-met (err u105))

;; Hurricane thresholds
(define-constant hurricane-wind-threshold u130) ;; mph
(define-constant hurricane-pressure-threshold u950) ;; mb

;; Earthquake thresholds
(define-constant earthquake-magnitude-threshold u60) ;; Richter * 10
(define-constant earthquake-depth-threshold u100) ;; km

;; Wildfire thresholds
(define-constant wildfire-area-threshold u10000) ;; acres
(define-constant wildfire-aqi-threshold u300) ;; air quality index

;; data vars
(define-data-var event-nonce uint u0)

;; data maps
(define-map authorized-oracles principal bool)
(define-map oracle-reputation principal uint)

;; Hurricane event data
(define-map hurricane-events
  uint
  {
    oracle: principal,
    timestamp: uint,
    location: (string-ascii 100),
    wind-speed: uint,
    pressure: uint,
    category: uint,
    triggered: bool,
    verified: bool
  }
)

;; Earthquake event data
(define-map earthquake-events
  uint
  {
    oracle: principal,
    timestamp: uint,
    location: (string-ascii 100),
    magnitude: uint,
    depth: uint,
    epicenter-lat: int,
    epicenter-lon: int,
    triggered: bool,
    verified: bool
  }
)

;; Wildfire event data
(define-map wildfire-events
  uint
  {
    oracle: principal,
    timestamp: uint,
    location: (string-ascii 100),
    burn-area: uint,
    containment-percent: uint,
    aqi: uint,
    triggered: bool,
    verified: bool
  }
)

;; Track active triggers for bond contracts
(define-map active-triggers
  { event-type: (string-ascii 20), event-id: uint }
  { triggered-at: uint, payout-amount: uint }
)

;; public functions

;; Oracle management
(define-public (add-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles oracle true)
    (map-set oracle-reputation oracle u100)
    (ok true)
  )
)

(define-public (remove-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-oracles oracle false)
    (ok true)
  )
)

;; Hurricane event submission
(define-public (submit-hurricane-event 
  (location (string-ascii 100))
  (wind-speed uint)
  (pressure uint)
  (category uint)
)
  (let
    (
      (event-id (increment-event-nonce))
      (triggered (check-hurricane-threshold wind-speed pressure))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (and (> wind-speed u0) (> pressure u0)) err-invalid-parameters)
    
    (map-set hurricane-events event-id
      {
        oracle: tx-sender,
        timestamp: stacks-block-height,
        location: location,
        wind-speed: wind-speed,
        pressure: pressure,
        category: category,
        triggered: triggered,
        verified: false
      }
    )
    
    (if triggered
      (begin
        (map-set active-triggers 
          { event-type: "hurricane", event-id: event-id }
          { triggered-at: stacks-block-height, payout-amount: u0 }
        )
        (update-oracle-reputation tx-sender u10)
        (ok { event-id: event-id, triggered: true })
      )
      (ok { event-id: event-id, triggered: false })
    )
  )
)

;; Earthquake event submission
(define-public (submit-earthquake-event
  (location (string-ascii 100))
  (magnitude uint)
  (depth uint)
  (epicenter-lat int)
  (epicenter-lon int)
)
  (let
    (
      (event-id (increment-event-nonce))
      (triggered (check-earthquake-threshold magnitude depth))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (and (> magnitude u0) (> depth u0)) err-invalid-parameters)
    
    (map-set earthquake-events event-id
      {
        oracle: tx-sender,
        timestamp: stacks-block-height,
        location: location,
        magnitude: magnitude,
        depth: depth,
        epicenter-lat: epicenter-lat,
        epicenter-lon: epicenter-lon,
        triggered: triggered,
        verified: false
      }
    )
    
    (if triggered
      (begin
        (map-set active-triggers
          { event-type: "earthquake", event-id: event-id }
          { triggered-at: stacks-block-height, payout-amount: u0 }
        )
        (update-oracle-reputation tx-sender u10)
        (ok { event-id: event-id, triggered: true })
      )
      (ok { event-id: event-id, triggered: false })
    )
  )
)

;; Wildfire event submission
(define-public (submit-wildfire-event
  (location (string-ascii 100))
  (burn-area uint)
  (containment-percent uint)
  (aqi uint)
)
  (let
    (
      (event-id (increment-event-nonce))
      (triggered (check-wildfire-threshold burn-area aqi))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (and (> burn-area u0) (<= containment-percent u100)) err-invalid-parameters)
    
    (map-set wildfire-events event-id
      {
        oracle: tx-sender,
        timestamp: stacks-block-height,
        location: location,
        burn-area: burn-area,
        containment-percent: containment-percent,
        aqi: aqi,
        triggered: triggered,
        verified: false
      }
    )
    
    (if triggered
      (begin
        (map-set active-triggers
          { event-type: "wildfire", event-id: event-id }
          { triggered-at: stacks-block-height, payout-amount: u0 }
        )
        (update-oracle-reputation tx-sender u10)
        (ok { event-id: event-id, triggered: true })
      )
      (ok { event-id: event-id, triggered: false })
    )
  )
)

;; Verify event (multi-oracle consensus)
(define-public (verify-hurricane-event (event-id uint))
  (let
    (
      (event (unwrap! (map-get? hurricane-events event-id) err-event-not-found))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (not (is-eq tx-sender (get oracle event))) err-unauthorized-oracle)
    
    (map-set hurricane-events event-id (merge event { verified: true }))
    (update-oracle-reputation tx-sender u5)
    (ok true)
  )
)

(define-public (verify-earthquake-event (event-id uint))
  (let
    (
      (event (unwrap! (map-get? earthquake-events event-id) err-event-not-found))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (not (is-eq tx-sender (get oracle event))) err-unauthorized-oracle)
    
    (map-set earthquake-events event-id (merge event { verified: true }))
    (update-oracle-reputation tx-sender u5)
    (ok true)
  )
)

(define-public (verify-wildfire-event (event-id uint))
  (let
    (
      (event (unwrap! (map-get? wildfire-events event-id) err-event-not-found))
    )
    (asserts! (is-authorized-oracle tx-sender) err-unauthorized-oracle)
    (asserts! (not (is-eq tx-sender (get oracle event))) err-unauthorized-oracle)
    
    (map-set wildfire-events event-id (merge event { verified: true }))
    (update-oracle-reputation tx-sender u5)
    (ok true)
  )
)

;; read only functions
(define-read-only (get-hurricane-event (event-id uint))
  (map-get? hurricane-events event-id)
)

(define-read-only (get-earthquake-event (event-id uint))
  (map-get? earthquake-events event-id)
)

(define-read-only (get-wildfire-event (event-id uint))
  (map-get? wildfire-events event-id)
)

(define-read-only (get-oracle-reputation (oracle principal))
  (default-to u0 (map-get? oracle-reputation oracle))
)

(define-read-only (is-oracle-authorized (oracle principal))
  (is-authorized-oracle oracle)
)

(define-read-only (get-active-trigger (event-type (string-ascii 20)) (event-id uint))
  (map-get? active-triggers { event-type: event-type, event-id: event-id })
)

(define-read-only (get-current-event-nonce)
  (var-get event-nonce)
)

;; private functions
(define-private (is-authorized-oracle (oracle principal))
  (default-to false (map-get? authorized-oracles oracle))
)

(define-private (increment-event-nonce)
  (let ((current-nonce (var-get event-nonce)))
    (var-set event-nonce (+ current-nonce u1))
    current-nonce
  )
)

(define-private (update-oracle-reputation (oracle principal) (points uint))
  (let ((current-rep (default-to u0 (map-get? oracle-reputation oracle))))
    (map-set oracle-reputation oracle (+ current-rep points))
  )
)

(define-private (check-hurricane-threshold (wind-speed uint) (pressure uint))
  (or 
    (>= wind-speed hurricane-wind-threshold)
    (<= pressure hurricane-pressure-threshold)
  )
)

(define-private (check-earthquake-threshold (magnitude uint) (depth uint))
  (and
    (>= magnitude earthquake-magnitude-threshold)
    (<= depth earthquake-depth-threshold)
  )
)

(define-private (check-wildfire-threshold (burn-area uint) (aqi uint))
  (or
    (>= burn-area wildfire-area-threshold)
    (>= aqi wildfire-aqi-threshold)
  )
)

