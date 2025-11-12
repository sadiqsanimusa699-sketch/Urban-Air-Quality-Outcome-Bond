;; title: exposure-adjuster
;; version: 1.0.0
;; summary: Population-weighted exposure normalization across census blocks
;; description: Calculates exposure metrics weighted by population for accurate impact assessment

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-authorized (err u201))
(define-constant err-block-not-found (err u202))
(define-constant err-invalid-population (err u203))
(define-constant err-invalid-exposure (err u204))
(define-constant err-no-baseline (err u205))
(define-constant err-duplicate-block (err u206))
(define-constant err-calculation-error (err u207))

;; Scaling factor for percentage calculations (basis points)
(define-constant percentage-scale u10000)

;; Data Variables
(define-data-var census-block-count uint u0)
(define-data-var total-population uint u0)
(define-data-var baseline-established bool false)
(define-data-var baseline-timestamp uint u0)

;; Data Maps

;; Census block data with population
(define-map census-blocks
  { block-id: (string-ascii 32) }
  {
    name: (string-ascii 100),
    population: uint,
    area-sqkm: uint,
    registered-date: uint,
    is-active: bool
  }
)

;; Current exposure levels per block
(define-map current-exposure
  { block-id: (string-ascii 32) }
  {
    pm25-avg: uint,
    no2-avg: uint,
    measurement-count: uint,
    last-updated: uint,
    weighted-exposure: uint
  }
)

;; Baseline exposure levels per block
(define-map baseline-exposure
  { block-id: (string-ascii 32) }
  {
    pm25-baseline: uint,
    no2-baseline: uint,
    timestamp: uint
  }
)

;; Historical exposure snapshots
(define-map exposure-snapshots
  { snapshot-id: uint }
  {
    timestamp: uint,
    total-weighted-pm25: uint,
    total-weighted-no2: uint,
    population-covered: uint
  }
)

(define-data-var snapshot-count uint u0)

;; Reduction metrics per block
(define-map reduction-metrics
  { block-id: (string-ascii 32) }
  {
    pm25-reduction-pct: uint,
    no2-reduction-pct: uint,
    combined-score: uint,
    last-calculated: uint
  }
)

;; Read-only functions

(define-read-only (get-census-block (block-id (string-ascii 32)))
  (map-get? census-blocks { block-id: block-id })
)

(define-read-only (get-current-exposure (block-id (string-ascii 32)))
  (map-get? current-exposure { block-id: block-id })
)

(define-read-only (get-baseline-exposure (block-id (string-ascii 32)))
  (map-get? baseline-exposure { block-id: block-id })
)

(define-read-only (get-reduction-metrics (block-id (string-ascii 32)))
  (map-get? reduction-metrics { block-id: block-id })
)

(define-read-only (get-total-population)
  (ok (var-get total-population))
)

(define-read-only (get-census-block-count)
  (ok (var-get census-block-count))
)

(define-read-only (is-baseline-established)
  (ok (var-get baseline-established))
)

(define-read-only (get-snapshot (snapshot-id uint))
  (map-get? exposure-snapshots { snapshot-id: snapshot-id })
)

;; Private functions

(define-private (calculate-weighted-exposure (exposure uint) (population uint) (total-pop uint))
  (if (is-eq total-pop u0)
    u0
    (/ (* exposure population) total-pop)
  )
)

(define-private (calculate-percentage-reduction (baseline uint) (current uint))
  (if (is-eq baseline u0)
    u0
    (if (>= current baseline)
      u0
      (/ (* (- baseline current) percentage-scale) baseline)
    )
  )
)

(define-private (calculate-combined-score (pm25-reduction uint) (no2-reduction uint))
  ;; Weighted average: 60% PM2.5, 40% NO2
  (/ (+ (* pm25-reduction u60) (* no2-reduction u40)) u100)
)

;; Public functions

;; Register a census block
(define-public (register-census-block
    (block-id (string-ascii 32))
    (name (string-ascii 100))
    (population uint)
    (area-sqkm uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> population u0) err-invalid-population)
    (asserts! (is-none (map-get? census-blocks { block-id: block-id })) err-duplicate-block)
    
    (map-set census-blocks
      { block-id: block-id }
      {
        name: name,
        population: population,
        area-sqkm: area-sqkm,
        registered-date: stacks-block-height,
        is-active: true
      }
    )
    
    (var-set census-block-count (+ (var-get census-block-count) u1))
    (var-set total-population (+ (var-get total-population) population))
    (ok true)
  )
)

;; Update exposure data for a census block
(define-public (update-exposure
    (block-id (string-ascii 32))
    (pm25-avg uint)
    (no2-avg uint)
    (measurement-count uint))
  (let (
    (block (unwrap! (map-get? census-blocks { block-id: block-id }) err-block-not-found))
    (total-pop (var-get total-population))
    (weighted (calculate-weighted-exposure pm25-avg (get population block) total-pop))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get is-active block) err-block-not-found)
    
    (map-set current-exposure
      { block-id: block-id }
      {
        pm25-avg: pm25-avg,
        no2-avg: no2-avg,
        measurement-count: measurement-count,
        last-updated: stacks-block-height,
        weighted-exposure: weighted
      }
    )
    (ok true)
  )
)

;; Establish baseline exposure levels
(define-public (establish-baseline (block-id (string-ascii 32)))
  (let (
    (current (unwrap! (map-get? current-exposure { block-id: block-id }) err-invalid-exposure))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set baseline-exposure
      { block-id: block-id }
      {
        pm25-baseline: (get pm25-avg current),
        no2-baseline: (get no2-avg current),
        timestamp: stacks-block-height
      }
    )
    
    (if (not (var-get baseline-established))
      (begin
        (var-set baseline-established true)
        (var-set baseline-timestamp stacks-block-height)
      )
      true
    )
    (ok true)
  )
)

;; Calculate reduction metrics for a block
(define-public (calculate-reduction (block-id (string-ascii 32)))
  (let (
    (current (unwrap! (map-get? current-exposure { block-id: block-id }) err-invalid-exposure))
    (baseline (unwrap! (map-get? baseline-exposure { block-id: block-id }) err-no-baseline))
    (pm25-reduction (calculate-percentage-reduction 
                      (get pm25-baseline baseline) 
                      (get pm25-avg current)))
    (no2-reduction (calculate-percentage-reduction 
                     (get no2-baseline baseline) 
                     (get no2-avg current)))
    (combined (calculate-combined-score pm25-reduction no2-reduction))
  )
    (map-set reduction-metrics
      { block-id: block-id }
      {
        pm25-reduction-pct: pm25-reduction,
        no2-reduction-pct: no2-reduction,
        combined-score: combined,
        last-calculated: stacks-block-height
      }
    )
    (ok combined)
  )
)

;; Create exposure snapshot for historical tracking
(define-public (create-snapshot)
  (let (
    (snapshot-id (var-get snapshot-count))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set exposure-snapshots
      { snapshot-id: snapshot-id }
      {
        timestamp: stacks-block-height,
        total-weighted-pm25: u0,
        total-weighted-no2: u0,
        population-covered: (var-get total-population)
      }
    )
    
    (var-set snapshot-count (+ snapshot-id u1))
    (ok snapshot-id)
  )
)

;; Deactivate a census block
(define-public (deactivate-block (block-id (string-ascii 32)))
  (let (
    (block (unwrap! (map-get? census-blocks { block-id: block-id }) err-block-not-found))
  )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set census-blocks
      { block-id: block-id }
      (merge block { is-active: false })
    )
    
    (var-set total-population (- (var-get total-population) (get population block)))
    (ok true)
  )
)

;; Batch calculate reductions for efficiency
(define-public (batch-calculate-reductions 
    (block-id-1 (string-ascii 32))
    (block-id-2 (string-ascii 32))
    (block-id-3 (string-ascii 32)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (try! (calculate-reduction block-id-1))
    (try! (calculate-reduction block-id-2))
    (calculate-reduction block-id-3)
  )
)

