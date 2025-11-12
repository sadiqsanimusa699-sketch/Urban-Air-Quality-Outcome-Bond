;; title: air-quality-oracle
;; version: 1.0.0
;; summary: Certified sensor network with QA/QC and third-party audits
;; description: Manages air quality measurements for PM2.5 and NO2 with validation

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-sensor-not-found (err u102))
(define-constant err-sensor-inactive (err u103))
(define-constant err-invalid-measurement (err u104))
(define-constant err-duplicate-sensor (err u105))
(define-constant err-measurement-too-old (err u106))
(define-constant err-auditor-exists (err u107))

;; Maximum acceptable values (ug/m3)
(define-constant max-pm25 u500)
(define-constant max-no2 u400)

;; Data Variables
(define-data-var sensor-count uint u0)
(define-data-var measurement-count uint u0)
(define-data-var auditor-count uint u0)

;; Data Maps

;; Sensor registry with certification details
(define-map sensors
  { sensor-id: (string-ascii 64) }
  {
    operator: principal,
    location: (string-ascii 100),
    latitude: int,
    longitude: int,
    certified-date: uint,
    last-calibration: uint,
    is-active: bool,
    measurement-count: uint
  }
)

;; Air quality measurements
(define-map measurements
  { measurement-id: uint }
  {
    sensor-id: (string-ascii 64),
    timestamp: uint,
    pm25: uint,
    no2: uint,
    temperature: int,
    humidity: uint,
    validated: bool,
    auditor: (optional principal)
  }
)

;; Sensor to measurement index
(define-map sensor-measurements
  { sensor-id: (string-ascii 64), index: uint }
  { measurement-id: uint }
)

;; Authorized auditors
(define-map auditors
  { auditor: principal }
  {
    organization: (string-ascii 100),
    certified-date: uint,
    is-active: bool,
    audit-count: uint
  }
)

;; Read-only functions

(define-read-only (get-sensor (sensor-id (string-ascii 64)))
  (map-get? sensors { sensor-id: sensor-id })
)

(define-read-only (get-measurement (measurement-id uint))
  (map-get? measurements { measurement-id: measurement-id })
)

(define-read-only (get-auditor (auditor principal))
  (map-get? auditors { auditor: auditor })
)

(define-read-only (get-sensor-count)
  (ok (var-get sensor-count))
)

(define-read-only (get-measurement-count)
  (ok (var-get measurement-count))
)

(define-read-only (is-sensor-active (sensor-id (string-ascii 64)))
  (match (map-get? sensors { sensor-id: sensor-id })
    sensor (ok (get is-active sensor))
    (err err-sensor-not-found)
  )
)

(define-read-only (get-sensor-measurement (sensor-id (string-ascii 64)) (index uint))
  (match (map-get? sensor-measurements { sensor-id: sensor-id, index: index })
    entry (map-get? measurements { measurement-id: (get measurement-id entry) })
    none
  )
)

;; Private functions

(define-private (is-valid-pm25 (value uint))
  (and (> value u0) (<= value max-pm25))
)

(define-private (is-valid-no2 (value uint))
  (and (> value u0) (<= value max-no2))
)

(define-private (is-auditor-active (auditor principal))
  (match (map-get? auditors { auditor: auditor })
    auditor-data (get is-active auditor-data)
    false
  )
)

;; Public functions

;; Register a new certified sensor
(define-public (register-sensor 
    (sensor-id (string-ascii 64))
    (location (string-ascii 100))
    (latitude int)
    (longitude int))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? sensors { sensor-id: sensor-id })) err-duplicate-sensor)
    (map-set sensors
      { sensor-id: sensor-id }
      {
        operator: tx-sender,
        location: location,
        latitude: latitude,
        longitude: longitude,
        certified-date: stacks-block-height,
        last-calibration: stacks-block-height,
        is-active: true,
        measurement-count: u0
      }
    )
    (var-set sensor-count (+ (var-get sensor-count) u1))
    (ok true)
  )
)

;; Update sensor calibration date
(define-public (update-calibration (sensor-id (string-ascii 64)))
  (let ((sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor { last-calibration: stacks-block-height })
    )
    (ok true)
  )
)

;; Deactivate a sensor
(define-public (deactivate-sensor (sensor-id (string-ascii 64)))
  (let ((sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor { is-active: false })
    )
    (ok true)
  )
)

;; Submit air quality measurement
(define-public (submit-measurement
    (sensor-id (string-ascii 64))
    (pm25 uint)
    (no2 uint)
    (temperature int)
    (humidity uint))
  (let (
    (sensor (unwrap! (map-get? sensors { sensor-id: sensor-id }) err-sensor-not-found))
    (measurement-id (var-get measurement-count))
    (sensor-index (get measurement-count sensor))
  )
    (asserts! (get is-active sensor) err-sensor-inactive)
    (asserts! (is-valid-pm25 pm25) err-invalid-measurement)
    (asserts! (is-valid-no2 no2) err-invalid-measurement)
    
    (map-set measurements
      { measurement-id: measurement-id }
      {
        sensor-id: sensor-id,
        timestamp: stacks-block-height,
        pm25: pm25,
        no2: no2,
        temperature: temperature,
        humidity: humidity,
        validated: false,
        auditor: none
      }
    )
    
    (map-set sensor-measurements
      { sensor-id: sensor-id, index: sensor-index }
      { measurement-id: measurement-id }
    )
    
    (map-set sensors
      { sensor-id: sensor-id }
      (merge sensor { measurement-count: (+ sensor-index u1) })
    )
    
    (var-set measurement-count (+ measurement-id u1))
    (ok measurement-id)
  )
)

;; Register an auditor
(define-public (register-auditor 
    (auditor principal)
    (organization (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (map-get? auditors { auditor: auditor })) err-auditor-exists)
    (map-set auditors
      { auditor: auditor }
      {
        organization: organization,
        certified-date: stacks-block-height,
        is-active: true,
        audit-count: u0
      }
    )
    (var-set auditor-count (+ (var-get auditor-count) u1))
    (ok true)
  )
)

;; Validate a measurement (auditor only)
(define-public (validate-measurement (measurement-id uint))
  (let (
    (measurement (unwrap! (map-get? measurements { measurement-id: measurement-id }) err-invalid-measurement))
    (auditor-data (unwrap! (map-get? auditors { auditor: tx-sender }) err-not-authorized))
  )
    (asserts! (get is-active auditor-data) err-not-authorized)
    (asserts! (not (get validated measurement)) err-invalid-measurement)
    
    (map-set measurements
      { measurement-id: measurement-id }
      (merge measurement { validated: true, auditor: (some tx-sender) })
    )
    
    (map-set auditors
      { auditor: tx-sender }
      (merge auditor-data { audit-count: (+ (get audit-count auditor-data) u1) })
    )
    
    (ok true)
  )
)

