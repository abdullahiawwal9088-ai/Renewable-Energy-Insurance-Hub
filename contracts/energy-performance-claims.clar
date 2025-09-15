;; title: energy-performance-claims
;; version: 1.0
;; summary: Automated claims processing for underperforming renewable energy installations
;; description: Handles policy creation, claim submission, automated evaluation, payout calculation, and insurance pool management

;; constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-INVALID-DATA (err u400))
(define-constant ERR-DATA-NOT-FOUND (err u404))
(define-constant ERR-ALREADY-EXISTS (err u409))
(define-constant ERR-INSUFFICIENT-FUNDS (err u402))
(define-constant ERR-POLICY-EXPIRED (err u410))
(define-constant ERR-CLAIM-REJECTED (err u422))
(define-constant ERR-POLICY-INACTIVE (err u423))
(define-constant ERR-CLAIM-ALREADY-PROCESSED (err u424))
(define-constant POLICY-SOLAR "SOLAR")
(define-constant POLICY-WIND "WIND")
(define-constant POLICY-HYBRID "HYBRID")
(define-constant MIN-COVERAGE-DURATION u30) ;; Minimum 30 days
(define-constant MAX-COVERAGE-DURATION u365) ;; Maximum 365 days
(define-constant MIN-GUARANTEE-THRESHOLD u70) ;; Minimum 70% performance guarantee
(define-constant MAX-GUARANTEE-THRESHOLD u95) ;; Maximum 95% performance guarantee
(define-constant CLAIM-PROCESSING-FEE u5000) ;; 0.005 STX in micro-tokens
(define-constant SECONDS-PER-DAY u86400)

;; data maps
(define-map insurance-policies
  { policy-id: (string-ascii 50) }
  {
    policyholder: principal,
    installation-id: (string-ascii 50),
    policy-type: (string-ascii 10), ;; SOLAR, WIND, or HYBRID
    guaranteed-performance: uint, ;; percentage * 10 (e.g., 850 = 85%)
    coverage-amount: uint, ;; Maximum payout in micro-STX
    premium-paid: uint, ;; Premium amount in micro-STX
    coverage-start: uint, ;; Block height
    coverage-end: uint, ;; Block height
    created-at: uint,
    active: bool,
    claims-count: uint,
    total-payouts: uint
  }
)

(define-map performance-claims
  { claim-id: (string-ascii 50) }
  {
    policy-id: (string-ascii 50),
    claimant: principal,
    claim-period-start: uint,
    claim-period-end: uint,
    expected-output: uint, ;; kWh
    actual-output: uint, ;; kWh
    performance-ratio: uint, ;; percentage * 10
    weather-impact-factor: uint, ;; percentage * 10
    claimed-amount: uint, ;; micro-STX
    approved-amount: uint, ;; micro-STX
    submission-date: uint,
    evaluation-date: uint,
    payout-date: uint,
    status: (string-ascii 20), ;; SUBMITTED, EVALUATING, APPROVED, REJECTED, PAID
    rejection-reason: (string-ascii 100),
    evaluator: (optional principal)
  }
)

(define-map insurance-pool
  { pool-type: (string-ascii 10) }
  {
    total-funds: uint, ;; micro-STX
    active-policies: uint,
    total-premiums: uint,
    total-payouts: uint,
    reserve-ratio: uint, ;; percentage * 10
    last-updated: uint
  }
)

(define-map authorized-evaluators
  { evaluator: principal }
  {
    name: (string-ascii 50),
    specialization: (string-ascii 10), ;; SOLAR, WIND, HYBRID
    authorized: bool,
    claims-evaluated: uint,
    accuracy-score: uint, ;; percentage * 10
    last-evaluation: uint
  }
)

(define-map policy-performance-data
  { policy-id: (string-ascii 50), period: uint }
  {
    expected-output: uint,
    actual-output: uint,
    weather-events: uint, ;; Count of significant weather events
    maintenance-hours: uint,
    availability: uint, ;; percentage * 10
    performance-factors: (string-ascii 200) ;; JSON-like string of factors
  }
)

(define-map claim-evidence
  { claim-id: (string-ascii 50) }
  {
    weather-data-hash: (string-ascii 64),
    performance-data-hash: (string-ascii 64),
    maintenance-logs-hash: (string-ascii 64),
    third-party-verification: bool,
    data-sources: (string-ascii 200),
    submitted-by: principal,
    verified: bool
  }
)

;; data vars
(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-policies-created uint u0)
(define-data-var total-claims-submitted uint u0)
(define-data-var total-claims-approved uint u0)
(define-data-var contract-active bool true)
(define-data-var minimum-reserve-ratio uint u200) ;; 20%
(define-data-var claim-evaluation-period uint u7) ;; 7 days to evaluate
(define-data-var max-claim-amount-ratio uint u1000) ;; 100% of coverage

;; private functions
(define-private (is-valid-policy-type (policy-type (string-ascii 10)))
  (or 
    (is-eq policy-type POLICY-SOLAR)
    (is-eq policy-type POLICY-WIND)
    (is-eq policy-type POLICY-HYBRID)
  )
)

(define-private (is-valid-guarantee-threshold (threshold uint))
  (and 
    (>= threshold MIN-GUARANTEE-THRESHOLD)
    (<= threshold MAX-GUARANTEE-THRESHOLD)
  )
)

(define-private (calculate-premium (coverage-amount uint) (policy-type (string-ascii 10)) (duration uint) (risk-factor uint))
  ;; Premium = (coverage-amount * base-rate * risk-factor * duration) / scaling-factor
  ;; Base rates: Solar=2%, Wind=3%, Hybrid=2.5%
  (let (
    (base-rate (if (is-eq policy-type POLICY-SOLAR)
      u20
      (if (is-eq policy-type POLICY-WIND)
        u30
        u25
      )
    ))
    (duration-factor (/ duration u30)) ;; Normalize to monthly
  )
    (/ (* (* (* coverage-amount base-rate) risk-factor) duration-factor) u100000)
  )
)

(define-private (calculate-performance-shortfall (expected uint) (actual uint) (guaranteed-ratio uint))
  (let (
    (guaranteed-output (/ (* expected guaranteed-ratio) u1000))
    (shortfall (if (< actual guaranteed-output)
      (- guaranteed-output actual)
      u0
    ))
  )
    shortfall
  )
)

(define-private (calculate-weather-adjustment (weather-impact uint) (shortfall uint))
  ;; Reduce payout based on weather impact (force majeure)
  ;; Higher weather impact reduces the claimable amount
  (let (
    (adjustment-factor (- u1000 (if (> weather-impact u800) u800 weather-impact))) ;; Max 80% weather impact
  )
    (/ (* shortfall adjustment-factor) u1000)
  )
)

(define-private (calculate-claim-payout (policy-id (string-ascii 50)) (shortfall uint) (weather-impact uint))
  (match (map-get? insurance-policies { policy-id: policy-id })
    policy-data 
    (let (
      (coverage-amount (get coverage-amount policy-data))
      (adjusted-shortfall (calculate-weather-adjustment weather-impact shortfall))
      ;; Calculate payout as percentage of coverage based on shortfall severity
      (temp-payout-ratio (/ (* adjusted-shortfall u1000) (get guaranteed-performance policy-data)))
      (payout-ratio (if (> temp-payout-ratio u1000) u1000 temp-payout-ratio))
      (calculated-payout (/ (* coverage-amount payout-ratio) u1000))
    )
      (if (> calculated-payout coverage-amount) coverage-amount calculated-payout)
    )
    u0
  )
)

(define-private (is-policy-active (policy-id (string-ascii 50)))
  (match (map-get? insurance-policies { policy-id: policy-id })
    policy-data
    (and 
      (get active policy-data)
      (>= stacks-block-height (get coverage-start policy-data))
      (<= stacks-block-height (get coverage-end policy-data))
    )
    false
  )
)

(define-private (is-authorized-evaluator (evaluator principal))
  (match (map-get? authorized-evaluators { evaluator: evaluator })
    evaluator-data (get authorized evaluator-data)
    false
  )
)

(define-private (update-pool-stats (pool-type (string-ascii 10)) (premium-amount uint))
  (let (
    (current-pool (default-to
      {
        total-funds: u0,
        active-policies: u0,
        total-premiums: u0,
        total-payouts: u0,
        reserve-ratio: u0,
        last-updated: u0
      }
      (map-get? insurance-pool { pool-type: pool-type })
    ))
  )
    (map-set insurance-pool
      { pool-type: pool-type }
      {
        total-funds: (+ (get total-funds current-pool) premium-amount),
        active-policies: (+ (get active-policies current-pool) u1),
        total-premiums: (+ (get total-premiums current-pool) premium-amount),
        total-payouts: (get total-payouts current-pool),
        reserve-ratio: (calculate-reserve-ratio (+ (get total-funds current-pool) premium-amount) (get total-payouts current-pool)),
        last-updated: stacks-block-height
      }
    )
  )
)

(define-private (calculate-reserve-ratio (funds uint) (payouts uint))
  (if (> funds u0)
    (/ (* (- funds payouts) u1000) funds)
    u0
  )
)

(define-private (generate-policy-id (installation-id (string-ascii 50)))
  (let (
    (current-id (var-get next-policy-id))
  )
    (var-set next-policy-id (+ current-id u1))
    ;; Simple concatenation for policy ID
    installation-id ;; In a real implementation, would generate unique ID
  )
)

(define-private (generate-claim-id (policy-id (string-ascii 50)))
  (let (
    (current-id (var-get next-claim-id))
  )
    (var-set next-claim-id (+ current-id u1))
    ;; Simple concatenation for claim ID
    policy-id ;; In a real implementation, would generate unique ID
  )
)

;; public functions
(define-public (create-policy 
  (installation-id (string-ascii 50)) 
  (policy-type (string-ascii 10)) 
  (guaranteed-performance uint) 
  (coverage-amount uint) 
  (coverage-duration uint)
  (risk-assessment uint)
)
  (let (
    (caller tx-sender)
    (policy-id (generate-policy-id installation-id))
    (premium (calculate-premium coverage-amount policy-type coverage-duration risk-assessment))
    (coverage-start stacks-block-height)
    (coverage-end (+ stacks-block-height (* coverage-duration SECONDS-PER-DAY)))
  )
    (asserts! (var-get contract-active) ERR-UNAUTHORIZED)
    (asserts! (is-valid-policy-type policy-type) ERR-INVALID-DATA)
    (asserts! (is-valid-guarantee-threshold guaranteed-performance) ERR-INVALID-DATA)
    (asserts! (>= coverage-duration MIN-COVERAGE-DURATION) ERR-INVALID-DATA)
    (asserts! (<= coverage-duration MAX-COVERAGE-DURATION) ERR-INVALID-DATA)
    (asserts! (> coverage-amount u0) ERR-INVALID-DATA)
    (asserts! (is-none (map-get? insurance-policies { policy-id: policy-id })) ERR-ALREADY-EXISTS)
    
    ;; In a real implementation, would handle STX payment here
    ;; (try! (stx-transfer? premium caller (as-contract tx-sender)))
    
    (ok (begin
      (map-set insurance-policies
        { policy-id: policy-id }
        {
          policyholder: caller,
          installation-id: installation-id,
          policy-type: policy-type,
          guaranteed-performance: guaranteed-performance,
          coverage-amount: coverage-amount,
          premium-paid: premium,
          coverage-start: coverage-start,
          coverage-end: coverage-end,
          created-at: stacks-block-height,
          active: true,
          claims-count: u0,
          total-payouts: u0
        }
      )
      (update-pool-stats policy-type premium)
      (var-set total-policies-created (+ (var-get total-policies-created) u1))
      policy-id
    ))
  )
)

(define-public (submit-claim 
  (policy-id (string-ascii 50)) 
  (claim-period-start uint) 
  (claim-period-end uint) 
  (expected-output uint) 
  (actual-output uint) 
  (weather-impact-factor uint)
  (evidence-hash (string-ascii 64))
)
  (let (
    (caller tx-sender)
    (claim-id (generate-claim-id policy-id))
    (policy-data (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-DATA-NOT-FOUND))
    (performance-ratio (/ (* actual-output u1000) expected-output))
    (shortfall (calculate-performance-shortfall expected-output actual-output (get guaranteed-performance policy-data)))
    (claimed-amount (calculate-claim-payout policy-id shortfall weather-impact-factor))
  )
    (asserts! (is-eq caller (get policyholder policy-data)) ERR-UNAUTHORIZED)
    (asserts! (is-policy-active policy-id) ERR-POLICY-EXPIRED)
    (asserts! (>= claim-period-start (get coverage-start policy-data)) ERR-INVALID-DATA)
    (asserts! (<= claim-period-end (get coverage-end policy-data)) ERR-INVALID-DATA)
    (asserts! (> expected-output u0) ERR-INVALID-DATA)
    (asserts! (> shortfall u0) ERR-INVALID-DATA)
    
    (ok (begin
      (map-set performance-claims
        { claim-id: claim-id }
        {
          policy-id: policy-id,
          claimant: caller,
          claim-period-start: claim-period-start,
          claim-period-end: claim-period-end,
          expected-output: expected-output,
          actual-output: actual-output,
          performance-ratio: performance-ratio,
          weather-impact-factor: weather-impact-factor,
          claimed-amount: claimed-amount,
          approved-amount: u0,
          submission-date: stacks-block-height,
          evaluation-date: u0,
          payout-date: u0,
          status: "SUBMITTED",
          rejection-reason: "",
          evaluator: none
        }
      )
      (map-set claim-evidence
        { claim-id: claim-id }
        {
          weather-data-hash: evidence-hash,
          performance-data-hash: evidence-hash,
          maintenance-logs-hash: evidence-hash,
          third-party-verification: false,
          data-sources: "oracle-data",
          submitted-by: caller,
          verified: false
        }
      )
      (var-set total-claims-submitted (+ (var-get total-claims-submitted) u1))
      ;; Update policy claims count
      (map-set insurance-policies
        { policy-id: policy-id }
        (merge policy-data { claims-count: (+ (get claims-count policy-data) u1) })
      )
      claim-id
    ))
  )
)

(define-public (evaluate-claim (claim-id (string-ascii 50)) (approved bool) (approved-amount uint) (rejection-reason (string-ascii 100)))
  (let (
    (caller tx-sender)
    (claim-data (unwrap! (map-get? performance-claims { claim-id: claim-id }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (is-authorized-evaluator caller) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get status claim-data) "SUBMITTED") ERR-CLAIM-ALREADY-PROCESSED)
    (asserts! (<= approved-amount (get claimed-amount claim-data)) ERR-INVALID-DATA)
    
    (ok (begin
      (map-set performance-claims
        { claim-id: claim-id }
        (merge claim-data {
          approved-amount: (if approved approved-amount u0),
          evaluation-date: stacks-block-height,
          status: (if approved "APPROVED" "REJECTED"),
          rejection-reason: (if approved "" rejection-reason),
          evaluator: (some caller)
        })
      )
      (if approved
        (var-set total-claims-approved (+ (var-get total-claims-approved) u1))
        true
      )
      ;; Update evaluator stats
      (match (map-get? authorized-evaluators { evaluator: caller })
        evaluator-data (map-set authorized-evaluators
          { evaluator: caller }
          (merge evaluator-data {
            claims-evaluated: (+ (get claims-evaluated evaluator-data) u1),
            last-evaluation: stacks-block-height
          })
        )
        false
      )
    ))
  )
)

(define-public (process-payout (claim-id (string-ascii 50)))
  (let (
    (caller tx-sender)
    (claim-data (unwrap! (map-get? performance-claims { claim-id: claim-id }) ERR-DATA-NOT-FOUND))
    (policy-data (unwrap! (map-get? insurance-policies { policy-id: (get policy-id claim-data) }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (is-eq (get status claim-data) "APPROVED") ERR-CLAIM-REJECTED)
    (asserts! (is-eq caller CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (> (get approved-amount claim-data) u0) ERR-INVALID-DATA)
    
    ;; In a real implementation, would handle STX transfer here
    ;; (try! (as-contract (stx-transfer? (get approved-amount claim-data) tx-sender (get claimant claim-data))))
    
    (ok (begin
      (map-set performance-claims
        { claim-id: claim-id }
        (merge claim-data {
          status: "PAID",
          payout-date: stacks-block-height
        })
      )
      ;; Update policy payout totals
      (map-set insurance-policies
        { policy-id: (get policy-id claim-data) }
        (merge policy-data {
          total-payouts: (+ (get total-payouts policy-data) (get approved-amount claim-data))
        })
      )
      ;; Update pool stats
      (match (map-get? insurance-pool { pool-type: (get policy-type policy-data) })
        pool-data (map-set insurance-pool
          { pool-type: (get policy-type policy-data) }
          (merge pool-data {
            total-payouts: (+ (get total-payouts pool-data) (get approved-amount claim-data)),
            last-updated: stacks-block-height
          })
        )
        false
      )
    ))
  )
)

(define-public (authorize-evaluator (evaluator principal) (name (string-ascii 50)) (specialization (string-ascii 10)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
    (asserts! (is-valid-policy-type specialization) ERR-INVALID-DATA)
    (ok (map-set authorized-evaluators
      { evaluator: evaluator }
      {
        name: name,
        specialization: specialization,
        authorized: true,
        claims-evaluated: u0,
        accuracy-score: u1000,
        last-evaluation: u0
      }
    ))
  )
)

(define-public (deactivate-policy (policy-id (string-ascii 50)))
  (let (
    (caller tx-sender)
    (policy-data (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR-DATA-NOT-FOUND))
  )
    (asserts! (or (is-eq caller (get policyholder policy-data)) (is-eq caller CONTRACT-OWNER)) ERR-UNAUTHORIZED)
    (ok (map-set insurance-policies
      { policy-id: policy-id }
      (merge policy-data { active: false })
    ))
  )
)

;; read only functions
(define-read-only (get-policy (policy-id (string-ascii 50)))
  (map-get? insurance-policies { policy-id: policy-id })
)

(define-read-only (get-claim (claim-id (string-ascii 50)))
  (map-get? performance-claims { claim-id: claim-id })
)

(define-read-only (get-pool-stats (pool-type (string-ascii 10)))
  (map-get? insurance-pool { pool-type: pool-type })
)

(define-read-only (get-evaluator-info (evaluator principal))
  (map-get? authorized-evaluators { evaluator: evaluator })
)

(define-read-only (get-claim-evidence (claim-id (string-ascii 50)))
  (map-get? claim-evidence { claim-id: claim-id })
)

(define-read-only (calculate-premium-quote (coverage-amount uint) (policy-type (string-ascii 10)) (duration uint) (risk-factor uint))
  (calculate-premium coverage-amount policy-type duration risk-factor)
)

(define-read-only (get-contract-stats)
  {
    total-policies: (var-get total-policies-created),
    total-claims-submitted: (var-get total-claims-submitted),
    total-claims-approved: (var-get total-claims-approved),
    contract-active: (var-get contract-active),
    minimum-reserve-ratio: (var-get minimum-reserve-ratio),
    contract-owner: CONTRACT-OWNER
  }
)

(define-read-only (validate-claim-eligibility (policy-id (string-ascii 50)) (expected-output uint) (actual-output uint))
  (match (map-get? insurance-policies { policy-id: policy-id })
    policy-data
    (let (
      (performance-ratio (/ (* actual-output u1000) expected-output))
      (guaranteed-performance (get guaranteed-performance policy-data))
      (shortfall (calculate-performance-shortfall expected-output actual-output guaranteed-performance))
    )
      {
        eligible: (and (is-policy-active policy-id) (> shortfall u0)),
        performance-ratio: performance-ratio,
        guaranteed-performance: guaranteed-performance,
        shortfall: shortfall,
        policy-active: (is-policy-active policy-id)
      }
    )
    {
      eligible: false,
      performance-ratio: u0,
      guaranteed-performance: u0,
      shortfall: u0,
      policy-active: false
    }
  )
)
