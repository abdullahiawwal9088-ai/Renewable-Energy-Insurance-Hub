;; title: solar-irradiance-oracle
;; version: 1.0
;; summary: Solar irradiance and cloud cover data integration for solar farm performance tracking
;; description: Provides real-time data collection, performance metrics, and historical data storage

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-INVALID-DATA (err u400))
(define-constant ERR-DATA-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant MAX-IRRADIANCE u1200) ;; Maximum solar irradiance in W/m^2
(define-constant MIN-IRRADIANCE u0)
(define-constant MAX-CLOUD-COVER u100) ;; Maximum cloud cover percentage
(define-constant MIN-CLOUD-COVER u0)
(define-constant SECONDS-PER-DAY u86400)

;; data maps
(define-map solar-farms
  { farm-id: (string-ascii 50) }
  {
    owner: principal,
    location: (string-ascii 100),
    capacity: uint, ;; in kW
    registered-at: uint,
    active: bool
  }
)

(define-map daily-solar-data
  { farm-id: (string-ascii 50), date: uint }
  {
    irradiance: uint, ;; W/m^2
    cloud-cover: uint, ;; percentage 0-100
    peak-hours: uint, ;; hours of peak sunlight
    actual-output: uint, ;; kWh produced
    expected-output: uint, ;; kWh expected
    data-source: (string-ascii 50),
    recorded-at: uint,
    validated: bool
  }
)

(define-map monthly-performance
  { farm-id: (string-ascii 50), month: uint, year: uint }
  {
    total-irradiance: uint,
    avg-irradiance: uint,
    avg-cloud-cover: uint,
    total-actual-output: uint,
    total-expected-output: uint,
    performance-ratio: uint, ;; percentage
    data-points: uint
  }
)

(define-map authorized-oracles
  { oracle: principal }
  { 
    name: (string-ascii 50),
    authorized: bool,
    data-points-submitted: uint,
    last-submission: uint
  }
)

;; data vars
(define-data-var next-farm-id uint u1)
(define-data-var total-farms uint u0)
(define-data-var total-data-points uint u0)
(define-data-var contract-active bool true)

;; private functions
(define-private (is-valid-irradiance (irradiance uint))
  (and 
    (>= irradiance MIN-IRRADIANCE)
    (<= irradiance MAX-IRRADIANCE)
  )
)

(define-private (is-valid-cloud-cover (cloud-cover uint))
  (and 
    (>= cloud-cover MIN-CLOUD-COVER)
    (<= cloud-cover MAX-CLOUD-COVER)
  )
)

(define-private (calculate-expected-output (capacity uint) (irradiance uint) (peak-hours uint))
  ;; Simple calculation: capacity * efficiency * peak-hours * (irradiance/1000)
  ;; Assuming 85% system efficiency
  (/ (* (* (* capacity u85) peak-hours) irradiance) u100000)
)

(define-private (calculate-performance-ratio (actual uint) (expected uint))
  (if (is-eq expected u0)
    u0
    (* (/ actual expected) u100)
  )
)

(define-private (get-day-from-timestamp (timestamp uint))
  (/ timestamp SECONDS-PER-DAY)
)

(define-private (is-authorized-oracle (oracle principal))
  (match (map-get? authorized-oracles { oracle: oracle })
    oracle-data (get authorized oracle-data)
    false
  )
)

(define-private (update-monthly-stats (farm-id (string-ascii 50)) (date uint) (irradiance uint) (cloud-cover uint) (actual-output uint) (expected-output uint))
  (let (
    (month (mod (/ date u2592000) u12)) ;; Approximate month calculation
    (year (/ date u31536000)) ;; Approximate year calculation
    (current-stats (default-to
      {
        total-irradiance: u0,
        avg-irradiance: u0,
        avg-cloud-cover: u0,
        total-actual-output: u0,
        total-expected-output: u0,
        performance-ratio: u0,
        data-points: u0
      }
      (map-get? monthly-performance { farm-id: farm-id, month: month, year: year })
    ))
    (new-data-points (+ (get data-points current-stats) u1))
    (new-total-irradiance (+ (get total-irradiance current-stats) irradiance))
    (new-avg-irradiance (/ new-total-irradiance new-data-points))
    (new-avg-cloud-cover (/ (+ (* (get avg-cloud-cover current-stats) (get data-points current-stats)) cloud-cover) new-data-points))
    (new-total-actual (+ (get total-actual-output current-stats) actual-output))
    (new-total-expected (+ (get total-expected-output current-stats) expected-output))
    (new-performance-ratio (calculate-performance-ratio new-total-actual new-total-expected))
  )
    (map-set monthly-performance
      { farm-id: farm-id, month: month, year: year }
      {
        total-irradiance: new-total-irradiance,
        avg-irradiance: new-avg-irradiance,
        avg-cloud-cover: new-avg-cloud-cover,
        total-actual-output: new-total-actual,
        total-expected-output: new-total-expected,
        performance-ratio: new-performance-ratio,
        data-points: new-data-points
      }
    )
  )
)

;; public functions
(define-public (register-solar-farm (farm-id (string-ascii 50)) (location (string-ascii 100)) (capacity uint))
  (let (
    (caller tx-sender)
  )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? solar-farms { farm-id: farm-id })) ERR-ALREADY-EXISTS)
    (asserts! (> capacity u0) ERR-INVALID-DATA)
    (ok (begin
      (map-set solar-farms
        { farm-id: farm-id }
        {
          owner: caller,
          location: location,
          capacity: capacity,
          registered-at: stacks-block-height,
          active: true
        }
      )
      (var-set total-farms (+ (var-get total-farms) u1))
      (var-set next-farm-id (+ (var-get next-farm-id) u1))
    ))
  )
)

(define-public (authorize-oracle (oracle principal) (name (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (ok (map-set authorized-oracles
      { oracle: oracle }
      {
        name: name,
        authorized: true,
        data-points-submitted: u0,
        last-submission: u0
      }
    ))
  )
)

(define-public (record-solar-data 
  (farm-id (string-ascii 50)) 
  (date uint) 
  (irradiance uint) 
  (cloud-cover uint) 
  (peak-hours uint) 
  (actual-output uint)
  (data-source (string-ascii 50))
)
  (let (
    (caller tx-sender)
    (farm-data (unwrap! (map-get? solar-farms { farm-id: farm-id }) ERR-DATA-NOT-FOUND))
    (expected-output (calculate-expected-output (get capacity farm-data) irradiance peak-hours))
    (day-key (get-day-from-timestamp date))
  )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (or (is-eq caller (get owner farm-data)) (is-authorized-oracle caller)) ERR-UNAUTHORIZED)
    (asserts! (is-valid-irradiance irradiance) ERR-INVALID-DATA)
    (asserts! (is-valid-cloud-cover cloud-cover) ERR-INVALID-DATA)
    (asserts! (> peak-hours u0) ERR-INVALID-DATA)
    (asserts! (get active farm-data) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? daily-solar-data { farm-id: farm-id, date: day-key })) ERR-ALREADY-EXISTS)
    
    (ok (begin
      (map-set daily-solar-data
        { farm-id: farm-id, date: day-key }
        {
          irradiance: irradiance,
          cloud-cover: cloud-cover,
          peak-hours: peak-hours,
          actual-output: actual-output,
          expected-output: expected-output,
          data-source: data-source,
          recorded-at: stacks-block-height,
          validated: false
        }
      )
      (update-monthly-stats farm-id day-key irradiance cloud-cover actual-output expected-output)
      (var-set total-data-points (+ (var-get total-data-points) u1))
      ;; Update oracle statistics if applicable
      (if (is-authorized-oracle caller)
        (match (map-get? authorized-oracles { oracle: caller })
          oracle-data (map-set authorized-oracles
            { oracle: caller }
            (merge oracle-data {
              data-points-submitted: (+ (get data-points-submitted oracle-data) u1),
              last-submission: stacks-block-height
            })
          )
          false
        )
        true
      )
    ))
  )
)

(define-public (validate-solar-data (farm-id (string-ascii 50)) (date uint))
  (let (
    (caller tx-sender)
    (day-key (get-day-from-timestamp date))
    (data (unwrap! (map-get? daily-solar-data { farm-id: farm-id, date: day-key }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-authorized-oracle caller)) ERR-UNAUTHORIZED)
    (asserts! (not (get validated data)) ERR-ALREADY-EXISTS)
    
    (ok (map-set daily-solar-data
      { farm-id: farm-id, date: day-key }
      (merge data { validated: true })
    ))
  )
)

(define-public (calculate-expected-output-public (capacity uint) (irradiance uint) (peak-hours uint))
  (ok (calculate-expected-output capacity irradiance peak-hours))
)

(define-public (deactivate-farm (farm-id (string-ascii 50)))
  (let (
    (caller tx-sender)
    (farm-data (unwrap! (map-get? solar-farms { farm-id: farm-id }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (is-eq caller (get owner farm-data)) ERR-UNAUTHORIZED)
    (ok (map-set solar-farms
      { farm-id: farm-id }
      (merge farm-data { active: false })
    ))
  )
)

;; read only functions
(define-read-only (get-solar-farm (farm-id (string-ascii 50)))
  (map-get? solar-farms { farm-id: farm-id })
)

(define-read-only (get-solar-data (farm-id (string-ascii 50)) (date uint))
  (map-get? daily-solar-data { farm-id: farm-id, date: (get-day-from-timestamp date) })
)

(define-read-only (get-monthly-performance (farm-id (string-ascii 50)) (month uint) (year uint))
  (map-get? monthly-performance { farm-id: farm-id, month: month, year: year })
)

(define-read-only (get-oracle-info (oracle principal))
  (map-get? authorized-oracles { oracle: oracle })
)

(define-read-only (get-contract-stats)
  {
    total-farms: (var-get total-farms),
    total-data-points: (var-get total-data-points),
    contract-active: (var-get contract-active),
    contract-owner: CONTRACT-OWNER
  }
)

(define-read-only (validate-solar-conditions (irradiance uint) (cloud-cover uint))
  {
    valid-irradiance: (is-valid-irradiance irradiance),
    valid-cloud-cover: (is-valid-cloud-cover cloud-cover),
    conditions-met: (and (is-valid-irradiance irradiance) (is-valid-cloud-cover cloud-cover))
  }
)
