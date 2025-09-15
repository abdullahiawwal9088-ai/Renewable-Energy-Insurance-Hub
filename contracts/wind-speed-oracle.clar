;; title: wind-speed-oracle
;; version: 1.0
;; summary: Wind speed and direction data oracle for wind farm output prediction
;; description: Provides continuous wind monitoring, turbine performance calculations, and predictive output modeling

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-INVALID-DATA (err u400))
(define-constant ERR-DATA-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-TURBINE-OFFLINE (err u503))
(define-constant MAX-WIND-SPEED u200) ;; Maximum wind speed in km/h
(define-constant MIN-WIND-SPEED u0)
(define-constant MAX-DIRECTION u360) ;; Wind direction in degrees
(define-constant MIN-DIRECTION u0)
(define-constant CUT-IN-SPEED u7) ;; Minimum wind speed for power generation (km/h)
(define-constant CUT-OUT-SPEED u90) ;; Maximum safe wind speed (km/h)
(define-constant OPTIMAL-SPEED u50) ;; Optimal wind speed for maximum efficiency
(define-constant SECONDS-PER-HOUR u3600)

;; data maps
(define-map wind-farms
  { farm-id: (string-ascii 50) }
  {
    owner: principal,
    location: (string-ascii 100),
    total-capacity: uint, ;; Total farm capacity in kW
    turbine-count: uint,
    hub-height: uint, ;; Average hub height in meters
    registered-at: uint,
    active: bool
  }
)

(define-map wind-turbines
  { farm-id: (string-ascii 50), turbine-id: (string-ascii 30) }
  {
    capacity: uint, ;; Individual turbine capacity in kW
    hub-height: uint, ;; Height in meters
    rotor-diameter: uint, ;; Diameter in meters
    cut-in-speed: uint, ;; km/h
    cut-out-speed: uint, ;; km/h
    rated-speed: uint, ;; km/h
    installed-at: uint,
    operational: bool,
    maintenance-mode: bool
  }
)

(define-map hourly-wind-data
  { farm-id: (string-ascii 50), timestamp: uint }
  {
    wind-speed: uint, ;; km/h
    wind-direction: uint, ;; degrees 0-360
    air-density: uint, ;; kg/m^3 * 1000 (scaled for precision)
    temperature: uint, ;; Celsius * 10 (scaled)
    pressure: uint, ;; hPa
    turbulence-intensity: uint, ;; percentage * 10
    gust-speed: uint, ;; km/h
    actual-output: uint, ;; kWh for the hour
    predicted-output: uint, ;; kWh predicted
    data-source: (string-ascii 50),
    recorded-at: uint,
    validated: bool
  }
)

(define-map turbine-performance
  { farm-id: (string-ascii 50), turbine-id: (string-ascii 30), date: uint }
  {
    avg-wind-speed: uint,
    max-wind-speed: uint,
    min-wind-speed: uint,
    operating-hours: uint,
    downtime-hours: uint,
    energy-generated: uint, ;; kWh
    capacity-factor: uint, ;; percentage * 10
    availability: uint, ;; percentage * 10
    performance-index: uint ;; percentage * 10
  }
)

(define-map monthly-wind-stats
  { farm-id: (string-ascii 50), month: uint, year: uint }
  {
    avg-wind-speed: uint,
    max-wind-speed: uint,
    prevailing-direction: uint,
    total-energy: uint,
    predicted-energy: uint,
    capacity-factor: uint, ;; percentage * 10
    availability: uint, ;; percentage * 10
    turbulence-events: uint,
    maintenance-hours: uint,
    data-points: uint
  }
)

(define-map authorized-weather-stations
  { station: principal }
  {
    name: (string-ascii 50),
    location: (string-ascii 100),
    authorized: bool,
    data-points-submitted: uint,
    last-submission: uint,
    accuracy-rating: uint ;; percentage * 10
  }
)

;; data vars
(define-data-var next-farm-id uint u1)
(define-data-var total-farms uint u0)
(define-data-var total-turbines uint u0)
(define-data-var total-wind-data-points uint u0)
(define-data-var contract-active bool true)
(define-data-var weather-data-fee uint u1000) ;; STX micro-tokens

;; private functions
(define-private (is-valid-wind-speed (speed uint))
  (and 
    (>= speed MIN-WIND-SPEED)
    (<= speed MAX-WIND-SPEED)
  )
)

(define-private (is-valid-direction (direction uint))
  (and 
    (>= direction MIN-DIRECTION)
    (< direction MAX-DIRECTION)
  )
)

(define-private (is-operational-wind-speed (speed uint))
  (and 
    (>= speed CUT-IN-SPEED)
    (<= speed CUT-OUT-SPEED)
  )
)

(define-private (calculate-wind-power (wind-speed uint) (air-density uint) (rotor-area uint))
  ;; P = 0.5 * rho * A * v^3
  ;; Simplified calculation scaled for integer math
  (/ (* (* (* air-density rotor-area) (* wind-speed wind-speed)) wind-speed) u2000000)
)

(define-private (get-power-coefficient (wind-speed uint) (rated-speed uint))
  ;; Simplified power coefficient curve
  (if (<= wind-speed rated-speed)
    (if (< wind-speed CUT-IN-SPEED)
      u0
      ;; Linear ramp up to rated speed
      (/ (* wind-speed u450) rated-speed)
    )
    ;; Constant power above rated speed
    u450
  )
)

(define-private (calculate-turbine-output (turbine-capacity uint) (wind-speed uint) (rated-speed uint) (air-density uint))
  (let (
    (power-coeff (get-power-coefficient wind-speed rated-speed))
    (density-factor (/ air-density u1225)) ;; Normalized to standard air density
  )
    (if (is-operational-wind-speed wind-speed)
      (/ (* (* turbine-capacity power-coeff) density-factor) u1000)
      u0
    )
  )
)

(define-private (calculate-capacity-factor (actual-output uint) (rated-capacity uint) (hours uint))
  (if (and (> rated-capacity u0) (> hours u0))
    (/ (* actual-output u1000) (* rated-capacity hours))
    u0
  )
)

(define-private (get-hour-from-timestamp (timestamp uint))
  (/ timestamp SECONDS-PER-HOUR)
)

(define-private (is-authorized-station (station principal))
  (match (map-get? authorized-weather-stations { station: station })
    station-data (get authorized station-data)
    false
  )
)

(define-private (calculate-rotor-area (diameter uint))
  ;; A = pi * r^2 = pi * (d/2)^2
  ;; Using approximation pi ~= 3.14159 * 100000 for precision
  (/ (* u314159 (* diameter diameter)) u400000)
)

(define-private (update-monthly-wind-stats (farm-id (string-ascii 50)) (timestamp uint) (wind-speed uint) (direction uint) (actual-output uint) (predicted-output uint))
  (let (
    (month (mod (/ timestamp u2592000) u12)) ;; Approximate month
    (year (/ timestamp u31536000)) ;; Approximate year
    (current-stats (default-to
      {
        avg-wind-speed: u0,
        max-wind-speed: u0,
        prevailing-direction: u0,
        total-energy: u0,
        predicted-energy: u0,
        capacity-factor: u0,
        availability: u0,
        turbulence-events: u0,
        maintenance-hours: u0,
        data-points: u0
      }
      (map-get? monthly-wind-stats { farm-id: farm-id, month: month, year: year })
    ))
    (new-data-points (+ (get data-points current-stats) u1))
    (new-avg-speed (/ (+ (* (get avg-wind-speed current-stats) (get data-points current-stats)) wind-speed) new-data-points))
    (new-max-speed (if (> wind-speed (get max-wind-speed current-stats)) wind-speed (get max-wind-speed current-stats)))
    (new-total-energy (+ (get total-energy current-stats) actual-output))
    (new-predicted-energy (+ (get predicted-energy current-stats) predicted-output))
  )
    (map-set monthly-wind-stats
      { farm-id: farm-id, month: month, year: year }
      (merge current-stats {
        avg-wind-speed: new-avg-speed,
        max-wind-speed: new-max-speed,
        total-energy: new-total-energy,
        predicted-energy: new-predicted-energy,
        data-points: new-data-points
      })
    )
  )
)

;; public functions
(define-public (register-wind-farm 
  (farm-id (string-ascii 50)) 
  (location (string-ascii 100)) 
  (total-capacity uint) 
  (turbine-count uint) 
  (hub-height uint)
)
  (let (
    (caller tx-sender)
  )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? wind-farms { farm-id: farm-id })) ERR-ALREADY-EXISTS)
    (asserts! (> total-capacity u0) ERR-INVALID-DATA)
    (asserts! (> turbine-count u0) ERR-INVALID-DATA)
    (asserts! (> hub-height u0) ERR-INVALID-DATA)
    
    (ok (begin
      (map-set wind-farms
        { farm-id: farm-id }
        {
          owner: caller,
          location: location,
          total-capacity: total-capacity,
          turbine-count: turbine-count,
          hub-height: hub-height,
          registered-at: stacks-block-height,
          active: true
        }
      )
      (var-set total-farms (+ (var-get total-farms) u1))
      (var-set next-farm-id (+ (var-get next-farm-id) u1))
    ))
  )
)

(define-public (register-turbine 
  (farm-id (string-ascii 50)) 
  (turbine-id (string-ascii 30)) 
  (capacity uint) 
  (hub-height uint) 
  (rotor-diameter uint) 
  (cut-in-speed uint) 
  (cut-out-speed uint) 
  (rated-speed uint)
)
  (let (
    (caller tx-sender)
    (farm-data (unwrap! (map-get? wind-farms { farm-id: farm-id }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (is-eq caller (get owner farm-data)) ERR-UNAUTHORIZED)
    (asserts! (is-none (map-get? wind-turbines { farm-id: farm-id, turbine-id: turbine-id })) ERR-ALREADY-EXISTS)
    (asserts! (> capacity u0) ERR-INVALID-DATA)
    (asserts! (> rotor-diameter u0) ERR-INVALID-DATA)
    (asserts! (< cut-in-speed rated-speed) ERR-INVALID-DATA)
    (asserts! (< rated-speed cut-out-speed) ERR-INVALID-DATA)
    
    (ok (begin
      (map-set wind-turbines
        { farm-id: farm-id, turbine-id: turbine-id }
        {
          capacity: capacity,
          hub-height: hub-height,
          rotor-diameter: rotor-diameter,
          cut-in-speed: cut-in-speed,
          cut-out-speed: cut-out-speed,
          rated-speed: rated-speed,
          installed-at: stacks-block-height,
          operational: true,
          maintenance-mode: false
        }
      )
      (var-set total-turbines (+ (var-get total-turbines) u1))
    ))
  )
)

(define-public (authorize-weather-station (station principal) (name (string-ascii 50)) (location (string-ascii 100)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (ok (map-set authorized-weather-stations
      { station: station }
      {
        name: name,
        location: location,
        authorized: true,
        data-points-submitted: u0,
        last-submission: u0,
        accuracy-rating: u1000
      }
    ))
  )
)

(define-public (record-wind-data 
  (farm-id (string-ascii 50)) 
  (timestamp uint) 
  (wind-speed uint) 
  (wind-direction uint) 
  (air-density uint) 
  (temperature uint) 
  (pressure uint) 
  (turbulence-intensity uint) 
  (gust-speed uint) 
  (actual-output uint)
  (data-source (string-ascii 50))
)
  (let (
    (caller tx-sender)
    (farm-data (unwrap! (map-get? wind-farms { farm-id: farm-id }) ERR-DATA-NOT-FOUND))
    (hour-key (get-hour-from-timestamp timestamp))
    (predicted-output (/ (* (get total-capacity farm-data) (get-power-coefficient wind-speed OPTIMAL-SPEED)) u1000))
  )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (or (is-eq caller (get owner farm-data)) (is-authorized-station caller)) ERR-UNAUTHORIZED)
    (asserts! (get active farm-data) ERR-UNAUTHORIZED)
    (asserts! (is-valid-wind-speed wind-speed) ERR-INVALID-DATA)
    (asserts! (is-valid-direction wind-direction) ERR-INVALID-DATA)
    (asserts! (> air-density u0) ERR-INVALID-DATA)
    (asserts! (is-none (map-get? hourly-wind-data { farm-id: farm-id, timestamp: hour-key })) ERR-ALREADY-EXISTS)
    
    (ok (begin
      (map-set hourly-wind-data
        { farm-id: farm-id, timestamp: hour-key }
        {
          wind-speed: wind-speed,
          wind-direction: wind-direction,
          air-density: air-density,
          temperature: temperature,
          pressure: pressure,
          turbulence-intensity: turbulence-intensity,
          gust-speed: gust-speed,
          actual-output: actual-output,
          predicted-output: predicted-output,
          data-source: data-source,
          recorded-at: stacks-block-height,
          validated: false
        }
      )
      (update-monthly-wind-stats farm-id hour-key wind-speed wind-direction actual-output predicted-output)
      (var-set total-wind-data-points (+ (var-get total-wind-data-points) u1))
      ;; Update station statistics
      (if (is-authorized-station caller)
        (match (map-get? authorized-weather-stations { station: caller })
          station-data (map-set authorized-weather-stations
            { station: caller }
            (merge station-data {
              data-points-submitted: (+ (get data-points-submitted station-data) u1),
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

(define-public (calculate-wind-output-prediction (capacity uint) (wind-speed uint) (air-density uint) (rotor-diameter uint) (rated-speed uint))
  (let (
    (rotor-area (calculate-rotor-area rotor-diameter))
    (turbine-output (calculate-turbine-output capacity wind-speed rated-speed air-density))
  )
    (ok {
      rotor-area: rotor-area,
      predicted-output: turbine-output,
      operational: (is-operational-wind-speed wind-speed)
    })
  )
)

(define-public (toggle-turbine-maintenance (farm-id (string-ascii 50)) (turbine-id (string-ascii 30)))
  (let (
    (caller tx-sender)
    (farm-data (unwrap! (map-get? wind-farms { farm-id: farm-id }) ERR-DATA-NOT-FOUND))
    (turbine-data (unwrap! (map-get? wind-turbines { farm-id: farm-id, turbine-id: turbine-id }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (is-eq caller (get owner farm-data)) ERR-UNAUTHORIZED)
    (ok (map-set wind-turbines
      { farm-id: farm-id, turbine-id: turbine-id }
      (merge turbine-data {
        maintenance-mode: (not (get maintenance-mode turbine-data))
      })
    ))
  )
)

(define-public (validate-wind-data (farm-id (string-ascii 50)) (timestamp uint))
  (let (
    (caller tx-sender)
    (hour-key (get-hour-from-timestamp timestamp))
    (data (unwrap! (map-get? hourly-wind-data { farm-id: farm-id, timestamp: hour-key }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (or (is-eq caller CONTRACT-OWNER) (is-authorized-station caller)) ERR-UNAUTHORIZED)
    (asserts! (not (get validated data)) ERR-ALREADY-EXISTS)
    
    (ok (map-set hourly-wind-data
      { farm-id: farm-id, timestamp: hour-key }
      (merge data { validated: true })
    ))
  )
)

;; read only functions
(define-read-only (get-wind-farm (farm-id (string-ascii 50)))
  (map-get? wind-farms { farm-id: farm-id })
)

(define-read-only (get-wind-turbine (farm-id (string-ascii 50)) (turbine-id (string-ascii 30)))
  (map-get? wind-turbines { farm-id: farm-id, turbine-id: turbine-id })
)

(define-read-only (get-wind-data (farm-id (string-ascii 50)) (timestamp uint))
  (map-get? hourly-wind-data { farm-id: farm-id, timestamp: (get-hour-from-timestamp timestamp) })
)

(define-read-only (get-monthly-wind-stats (farm-id (string-ascii 50)) (month uint) (year uint))
  (map-get? monthly-wind-stats { farm-id: farm-id, month: month, year: year })
)

(define-read-only (get-weather-station-info (station principal))
  (map-get? authorized-weather-stations { station: station })
)

(define-read-only (validate-wind-conditions (wind-speed uint) (wind-direction uint))
  {
    valid-speed: (is-valid-wind-speed wind-speed),
    valid-direction: (is-valid-direction wind-direction),
    operational-speed: (is-operational-wind-speed wind-speed),
    conditions-met: (and (is-valid-wind-speed wind-speed) (is-valid-direction wind-direction))
  }
)

(define-read-only (get-contract-stats)
  {
    total-farms: (var-get total-farms),
    total-turbines: (var-get total-turbines),
    total-data-points: (var-get total-wind-data-points),
    contract-active: (var-get contract-active),
    weather-data-fee: (var-get weather-data-fee),
    contract-owner: CONTRACT-OWNER
  }
)
