;; title: payout-curve
;; version: 1.0.0
;; summary: Nonlinear payouts by exposure reduction percentiles and duration
;; description: Manages outcome bond structure with tiered rewards for air quality improvements

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-not-authorized (err u301))
(define-constant err-bond-not-found (err u302))
(define-constant err-insufficient-funds (err u303))
(define-constant err-invalid-reduction (err u304))
(define-constant err-duration-not-met (err u305))
(define-constant err-already-paid (err u306))
(define-constant err-bond-inactive (err u307))
(define-constant err-invalid-tier (err u308))

;; Payout tiers (basis points - 100 = 1%)
(define-constant tier-1-threshold u1000)  ;; 10% reduction
(define-constant tier-2-threshold u2000)  ;; 20% reduction
(define-constant tier-3-threshold u3000)  ;; 30% reduction
(define-constant tier-4-threshold u4000)  ;; 40% reduction

;; Payout multipliers (basis points)
(define-constant tier-1-multiplier u100)   ;; 1x
(define-constant tier-2-multiplier u150)   ;; 1.5x
(define-constant tier-3-multiplier u225)   ;; 2.25x
(define-constant tier-4-multiplier u350)   ;; 3.5x

;; Duration requirements (blocks)
(define-constant min-duration-blocks u144)  ;; ~1 day

;; Scaling constant
(define-constant scale-factor u10000)

;; Data Variables
(define-data-var bond-count uint u0)
(define-data-var total-funded uint u0)
(define-data-var total-paid-out uint u0)
(define-data-var payout-count uint u0)

;; Data Maps

;; Outcome bond registry
(define-map outcome-bonds
  { bond-id: uint }
  {
    provider: principal,
    funder: principal,
    total-amount: uint,
    remaining-amount: uint,
    start-block: uint,
    end-block: uint,
    target-reduction: uint,
    is-active: bool,
    region: (string-ascii 50)
  }
)

;; Payout tier configuration
(define-map tier-config
  { tier: uint }
  {
    threshold: uint,
    multiplier: uint,
    base-payout: uint
  }
)

;; Performance records per bond
(define-map performance-records
  { bond-id: uint, period: uint }
  {
    reduction-achieved: uint,
    duration-blocks: uint,
    timestamp: uint,
    verified: bool
  }
)

;; Payout history
(define-map payout-history
  { payout-id: uint }
  {
    bond-id: uint,
    recipient: principal,
    amount: uint,
    reduction-pct: uint,
    tier: uint,
    timestamp: uint,
    period: uint
  }
)

;; Bond to payout tracking
(define-map bond-payouts
  { bond-id: uint }
  {
    total-paid: uint,
    payout-count: uint,
    last-payout: uint
  }
)

;; Read-only functions

(define-read-only (get-bond (bond-id uint))
  (map-get? outcome-bonds { bond-id: bond-id })
)

(define-read-only (get-tier-config (tier uint))
  (map-get? tier-config { tier: tier })
)

(define-read-only (get-performance (bond-id uint) (period uint))
  (map-get? performance-records { bond-id: bond-id, period: period })
)

(define-read-only (get-payout-history (payout-id uint))
  (map-get? payout-history { payout-id: payout-id })
)

(define-read-only (get-bond-payouts (bond-id uint))
  (map-get? bond-payouts { bond-id: bond-id })
)

(define-read-only (get-bond-count)
  (ok (var-get bond-count))
)

(define-read-only (get-total-stats)
  (ok {
    total-funded: (var-get total-funded),
    total-paid-out: (var-get total-paid-out),
    payout-count: (var-get payout-count)
  })
)

;; Private functions

(define-private (determine-tier (reduction-pct uint))
  (if (>= reduction-pct tier-4-threshold)
    u4
    (if (>= reduction-pct tier-3-threshold)
      u3
      (if (>= reduction-pct tier-2-threshold)
        u2
        (if (>= reduction-pct tier-1-threshold)
          u1
          u0
        )
      )
    )
  )
)

(define-private (get-tier-multiplier (tier uint))
  (if (is-eq tier u4)
    tier-4-multiplier
    (if (is-eq tier u3)
      tier-3-multiplier
      (if (is-eq tier u2)
        tier-2-multiplier
        (if (is-eq tier u1)
          tier-1-multiplier
          u0
        )
      )
    )
  )
)

(define-private (calculate-base-payout (bond-amount uint) (reduction-pct uint))
  (/ (* bond-amount reduction-pct) scale-factor)
)

(define-private (calculate-duration-bonus (duration uint))
  ;; Add 0.5% bonus per day sustained (144 blocks/day)
  (let ((days (/ duration u144)))
    (+ u100 (* days u5))
  )
)

(define-private (calculate-total-payout 
    (base-amount uint) 
    (tier uint) 
    (duration uint))
  (let (
    (tier-multiplier (get-tier-multiplier tier))
    (duration-bonus (calculate-duration-bonus duration))
    (multiplied (/ (* base-amount tier-multiplier) u100))
  )
    (/ (* multiplied duration-bonus) u100)
  )
)

;; Public functions

;; Create a new outcome bond
(define-public (create-bond
    (provider principal)
    (total-amount uint)
    (duration-blocks uint)
    (target-reduction uint)
    (region (string-ascii 50)))
  (let ((bond-id (var-get bond-count)))
    (asserts! (> total-amount u0) err-insufficient-funds)
    
    (map-set outcome-bonds
      { bond-id: bond-id }
      {
        provider: provider,
        funder: tx-sender,
        total-amount: total-amount,
        remaining-amount: total-amount,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height duration-blocks),
        target-reduction: target-reduction,
        is-active: true,
        region: region
      }
    )
    
    (map-set bond-payouts
      { bond-id: bond-id }
      {
        total-paid: u0,
        payout-count: u0,
        last-payout: u0
      }
    )
    
    (var-set bond-count (+ bond-id u1))
    (var-set total-funded (+ (var-get total-funded) total-amount))
    (ok bond-id)
  )
)

;; Record performance for a period
(define-public (record-performance
    (bond-id uint)
    (period uint)
    (reduction-achieved uint)
    (duration-blocks uint))
  (let ((bond (unwrap! (map-get? outcome-bonds { bond-id: bond-id }) err-bond-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get is-active bond) err-bond-inactive)
    (asserts! (>= duration-blocks min-duration-blocks) err-duration-not-met)
    
    (map-set performance-records
      { bond-id: bond-id, period: period }
      {
        reduction-achieved: reduction-achieved,
        duration-blocks: duration-blocks,
        timestamp: stacks-block-height,
        verified: true
      }
    )
    (ok true)
  )
)

;; Calculate and execute payout
(define-public (execute-payout
    (bond-id uint)
    (period uint))
  (let (
    (bond (unwrap! (map-get? outcome-bonds { bond-id: bond-id }) err-bond-not-found))
    (performance (unwrap! (map-get? performance-records { bond-id: bond-id, period: period }) err-invalid-reduction))
    (bond-payout-data (unwrap! (map-get? bond-payouts { bond-id: bond-id }) err-bond-not-found))
    (reduction-pct (get reduction-achieved performance))
    (duration (get duration-blocks performance))
    (tier (determine-tier reduction-pct))
    (base-payout (calculate-base-payout (get total-amount bond) reduction-pct))
    (final-payout (calculate-total-payout base-payout tier duration))
    (payout-id (var-get payout-count))
  )
    (asserts! (get is-active bond) err-bond-inactive)
    (asserts! (get verified performance) err-invalid-reduction)
    (asserts! (> tier u0) err-invalid-tier)
    (asserts! (<= final-payout (get remaining-amount bond)) err-insufficient-funds)
    
    ;; Record payout
    (map-set payout-history
      { payout-id: payout-id }
      {
        bond-id: bond-id,
        recipient: (get provider bond),
        amount: final-payout,
        reduction-pct: reduction-pct,
        tier: tier,
        timestamp: stacks-block-height,
        period: period
      }
    )
    
    ;; Update bond
    (map-set outcome-bonds
      { bond-id: bond-id }
      (merge bond { remaining-amount: (- (get remaining-amount bond) final-payout) })
    )
    
    ;; Update bond payout tracking
    (map-set bond-payouts
      { bond-id: bond-id }
      {
        total-paid: (+ (get total-paid bond-payout-data) final-payout),
        payout-count: (+ (get payout-count bond-payout-data) u1),
        last-payout: stacks-block-height
      }
    )
    
    ;; Update globals
    (var-set payout-count (+ payout-id u1))
    (var-set total-paid-out (+ (var-get total-paid-out) final-payout))
    
    (ok final-payout)
  )
)

;; Close a bond
(define-public (close-bond (bond-id uint))
  (let ((bond (unwrap! (map-get? outcome-bonds { bond-id: bond-id }) err-bond-not-found)))
    (asserts! (is-eq tx-sender (get funder bond)) err-not-authorized)
    (asserts! (>= stacks-block-height (get end-block bond)) err-bond-inactive)
    
    (map-set outcome-bonds
      { bond-id: bond-id }
      (merge bond { is-active: false })
    )
    (ok true)
  )
)

;; Initialize tier configuration (called once)
(define-public (initialize-tiers)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set tier-config { tier: u1 } { threshold: tier-1-threshold, multiplier: tier-1-multiplier, base-payout: u0 })
    (map-set tier-config { tier: u2 } { threshold: tier-2-threshold, multiplier: tier-2-multiplier, base-payout: u0 })
    (map-set tier-config { tier: u3 } { threshold: tier-3-threshold, multiplier: tier-3-multiplier, base-payout: u0 })
    (map-set tier-config { tier: u4 } { threshold: tier-4-threshold, multiplier: tier-4-multiplier, base-payout: u0 })
    (ok true)
  )
)

