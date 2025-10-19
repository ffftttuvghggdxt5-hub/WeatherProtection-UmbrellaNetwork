;; Inventory Management Monitor Contract
;; Track umbrella returns, repairs, and coordinate replacement of damaged units

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u300))
(define-constant ERR_NOT_FOUND (err u301))
(define-constant ERR_INVALID_STATUS (err u302))
(define-constant ERR_ALREADY_PROCESSED (err u303))
(define-constant ERR_INSUFFICIENT_BALANCE (err u304))
(define-constant ERR_INVALID_REPAIR_DATA (err u305))

;; Maintenance status constants
(define-constant MAINTENANCE_PENDING u1)
(define-constant MAINTENANCE_IN_PROGRESS u2)
(define-constant MAINTENANCE_COMPLETED u3)
(define-constant MAINTENANCE_FAILED u4)

;; Repair type constants
(define-constant REPAIR_CLEANING u1)
(define-constant REPAIR_FRAME u2)
(define-constant REPAIR_CANOPY u3)
(define-constant REPAIR_HANDLE u4)
(define-constant REPAIR_REPLACEMENT u5)

;; Data structures
(define-map maintenance-requests
    { request-id: uint }
    {
        umbrella-id: uint,
        reported-by: principal,
        issue-description: (string-ascii 512),
        severity: uint,
        status: uint,
        assigned-technician: (optional principal),
        request-time: uint,
        completion-time: (optional uint),
        repair-cost: uint
    }
)

(define-map repair-records
    { umbrella-id: uint, repair-id: uint }
    {
        repair-type: uint,
        technician: principal,
        start-time: uint,
        completion-time: (optional uint),
        parts-used: (list 10 (string-ascii 64)),
        labor-hours: uint,
        total-cost: uint,
        success: bool
    }
)

(define-map technician-profiles
    { technician: principal }
    {
        name: (string-ascii 64),
        specialization: uint,
        active: bool,
        total-repairs: uint,
        success-rate: uint,
        current-workload: uint,
        certification-level: uint
    }
)

(define-map inventory-alerts
    { alert-id: uint }
    {
        alert-type: uint,
        severity: uint,
        location-lat: int,
        location-lng: int,
        description: (string-ascii 256),
        created-by: principal,
        created-time: uint,
        resolved: bool,
        resolved-time: (optional uint)
    }
)

(define-map replacement-orders
    { order-id: uint }
    {
        umbrella-type: (string-ascii 64),
        quantity: uint,
        supplier: principal,
        order-date: uint,
        expected-delivery: uint,
        total-cost: uint,
        status: uint,
        delivery-location-lat: int,
        delivery-location-lng: int
    }
)

(define-map return-inspections
    { inspection-id: uint }
    {
        umbrella-id: uint,
        inspector: principal,
        return-condition: uint,
        detailed-notes: (string-ascii 512),
        inspection-time: uint,
        requires-maintenance: bool,
        estimated-repair-cost: uint,
        approved-for-redeployment: bool
    }
)

;; Global counters and tracking
(define-data-var next-request-id uint u1)
(define-data-var next-repair-id uint u1)
(define-data-var next-alert-id uint u1)
(define-data-var next-order-id uint u1)
(define-data-var next-inspection-id uint u1)
(define-data-var total-maintenance-cost uint u0)
(define-data-var active-technicians uint u0)

;; Report maintenance issue
(define-public (report-maintenance-issue (umbrella-id uint) (issue-description (string-ascii 512)) (severity uint))
    (let
        (
            (request-id (var-get next-request-id))
        )
        (asserts! (and (>= severity u1) (<= severity u5)) ERR_INVALID_STATUS)
        (asserts! (> (len issue-description) u0) ERR_INVALID_REPAIR_DATA)
        
        (map-set maintenance-requests
            { request-id: request-id }
            {
                umbrella-id: umbrella-id,
                reported-by: tx-sender,
                issue-description: issue-description,
                severity: severity,
                status: MAINTENANCE_PENDING,
                assigned-technician: none,
                request-time: stacks-block-height,
                completion-time: none,
                repair-cost: u0
            }
        )
        
        (var-set next-request-id (+ request-id u1))
        
        ;; Create alert if high severity
        (if (>= severity u4)
            (unwrap-panic (create-priority-alert umbrella-id severity))
            u0
        )
        
        (ok request-id)
    )
)

;; Register technician
(define-public (register-technician (name (string-ascii 64)) (specialization uint) (certification-level uint))
    (begin
        (asserts! (> (len name) u0) ERR_INVALID_REPAIR_DATA)
        (asserts! (and (>= specialization u1) (<= specialization u5)) ERR_INVALID_STATUS)
        (asserts! (and (>= certification-level u1) (<= certification-level u5)) ERR_INVALID_STATUS)
        
        (map-set technician-profiles
            { technician: tx-sender }
            {
                name: name,
                specialization: specialization,
                active: true,
                total-repairs: u0,
                success-rate: u100,
                current-workload: u0,
                certification-level: certification-level
            }
        )
        
        (var-set active-technicians (+ (var-get active-technicians) u1))
        (ok true)
    )
)

;; Assign technician to maintenance request
(define-public (assign-technician (request-id uint) (technician principal))
    (let
        (
            (request-data (unwrap! (map-get? maintenance-requests { request-id: request-id }) ERR_NOT_FOUND))
            (technician-data (unwrap! (map-get? technician-profiles { technician: technician }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get status request-data) MAINTENANCE_PENDING) ERR_ALREADY_PROCESSED)
        (asserts! (get active technician-data) ERR_UNAUTHORIZED)
        
        ;; Update request with assigned technician
        (map-set maintenance-requests
            { request-id: request-id }
            (merge request-data {
                assigned-technician: (some technician),
                status: MAINTENANCE_IN_PROGRESS
            })
        )
        
        ;; Update technician workload
        (map-set technician-profiles
            { technician: technician }
            (merge technician-data {
                current-workload: (+ (get current-workload technician-data) u1)
            })
        )
        
        (ok true)
    )
)

;; Start repair work
(define-public (start-repair (umbrella-id uint) (repair-type uint) (estimated-hours uint))
    (let
        (
            (repair-id (var-get next-repair-id))
            (technician-data (unwrap! (map-get? technician-profiles { technician: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (and (>= repair-type REPAIR_CLEANING) (<= repair-type REPAIR_REPLACEMENT)) ERR_INVALID_STATUS)
        (asserts! (get active technician-data) ERR_UNAUTHORIZED)
        (asserts! (> estimated-hours u0) ERR_INVALID_REPAIR_DATA)
        
        (map-set repair-records
            { umbrella-id: umbrella-id, repair-id: repair-id }
            {
                repair-type: repair-type,
                technician: tx-sender,
                start-time: stacks-block-height,
                completion-time: none,
                parts-used: (list),
                labor-hours: estimated-hours,
                total-cost: u0,
                success: false
            }
        )
        
        (var-set next-repair-id (+ repair-id u1))
        (ok repair-id)
    )
)

;; Complete repair work
(define-public (complete-repair (umbrella-id uint) (repair-id uint) (parts-used (list 10 (string-ascii 64))) 
                               (actual-hours uint) (total-cost uint) (success bool))
    (let
        (
            (repair-data (unwrap! (map-get? repair-records { umbrella-id: umbrella-id, repair-id: repair-id }) ERR_NOT_FOUND))
            (technician-data (unwrap! (map-get? technician-profiles { technician: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender (get technician repair-data)) ERR_UNAUTHORIZED)
        (asserts! (is-none (get completion-time repair-data)) ERR_ALREADY_PROCESSED)
        
        ;; Update repair record
        (map-set repair-records
            { umbrella-id: umbrella-id, repair-id: repair-id }
            (merge repair-data {
                completion-time: (some stacks-block-height),
                parts-used: parts-used,
                labor-hours: actual-hours,
                total-cost: total-cost,
                success: success
            })
        )
        
        ;; Update technician stats
        (let
            (
                (total-repairs (+ (get total-repairs technician-data) u1))
                (new-success-rate (if success 
                                    (/ (+ (* (get success-rate technician-data) (get total-repairs technician-data)) u100) total-repairs)
                                    (/ (* (get success-rate technician-data) (get total-repairs technician-data)) total-repairs)))
            )
            (map-set technician-profiles
                { technician: tx-sender }
                (merge technician-data {
                    total-repairs: total-repairs,
                    success-rate: new-success-rate,
                    current-workload: (if (> (get current-workload technician-data) u0) 
                                        (- (get current-workload technician-data) u1) 
                                        u0)
                })
            )
        )
        
        ;; Update global maintenance cost
        (var-set total-maintenance-cost (+ (var-get total-maintenance-cost) total-cost))
        
        (ok true)
    )
)

;; Conduct return inspection
(define-public (conduct-return-inspection (umbrella-id uint) (return-condition uint) 
                                         (detailed-notes (string-ascii 512)) (estimated-repair-cost uint))
    (let
        (
            (inspection-id (var-get next-inspection-id))
        )
        (asserts! (and (>= return-condition u1) (<= return-condition u5)) ERR_INVALID_STATUS)
        (asserts! (> (len detailed-notes) u0) ERR_INVALID_REPAIR_DATA)
        
        (let
            (
                (requires-maintenance (> return-condition u3))
                (approved-for-redeployment (<= return-condition u3))
            )
            (map-set return-inspections
                { inspection-id: inspection-id }
                {
                    umbrella-id: umbrella-id,
                    inspector: tx-sender,
                    return-condition: return-condition,
                    detailed-notes: detailed-notes,
                inspection-time: stacks-block-height,
                    requires-maintenance: requires-maintenance,
                    estimated-repair-cost: estimated-repair-cost,
                    approved-for-redeployment: approved-for-redeployment
                }
            )
        )
        
        (var-set next-inspection-id (+ inspection-id u1))
        
        ;; Auto-create maintenance request if needed
        (if (> return-condition u3)
            (unwrap-panic (report-maintenance-issue umbrella-id detailed-notes return-condition))
            u0
        )
        
        (ok inspection-id)
    )
)

;; Order replacement umbrellas
(define-public (order-replacements (umbrella-type (string-ascii 64)) (quantity uint) (supplier principal) 
                                  (expected-delivery uint) (total-cost uint) 
                                  (delivery-lat int) (delivery-lng int))
    (let
        (
            (order-id (var-get next-order-id))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (> quantity u0) ERR_INVALID_REPAIR_DATA)
        (asserts! (> (len umbrella-type) u0) ERR_INVALID_REPAIR_DATA)
        (asserts! (>= expected-delivery stacks-block-height) ERR_INVALID_REPAIR_DATA)
        
        (map-set replacement-orders
            { order-id: order-id }
            {
                umbrella-type: umbrella-type,
                quantity: quantity,
                supplier: supplier,
                order-date: stacks-block-height,
                expected-delivery: expected-delivery,
                total-cost: total-cost,
                status: u1,
                delivery-location-lat: delivery-lat,
                delivery-location-lng: delivery-lng
            }
        )
        
        (var-set next-order-id (+ order-id u1))
        (ok order-id)
    )
)

;; Create priority alert
(define-private (create-priority-alert (umbrella-id uint) (severity uint))
    (let
        (
            (alert-id (var-get next-alert-id))
        )
        (map-set inventory-alerts
            { alert-id: alert-id }
            {
                alert-type: u1,
                severity: severity,
                location-lat: 0,
                location-lng: 0,
                description: "High priority maintenance required",
                created-by: tx-sender,
                created-time: stacks-block-height,
                resolved: false,
                resolved-time: none
            }
        )
        
        (var-set next-alert-id (+ alert-id u1))
        (ok alert-id)
    )
)

;; Resolve alert
(define-public (resolve-alert (alert-id uint))
    (let
        (
            (alert-data (unwrap! (map-get? inventory-alerts { alert-id: alert-id }) ERR_NOT_FOUND))
        )
        (asserts! (or (is-eq tx-sender CONTRACT_OWNER) (is-eq tx-sender (get created-by alert-data))) ERR_UNAUTHORIZED)
        (asserts! (not (get resolved alert-data)) ERR_ALREADY_PROCESSED)
        
        (map-set inventory-alerts
            { alert-id: alert-id }
            (merge alert-data {
                resolved: true,
                resolved-time: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-maintenance-request (request-id uint))
    (map-get? maintenance-requests { request-id: request-id })
)

(define-read-only (get-repair-record (umbrella-id uint) (repair-id uint))
    (map-get? repair-records { umbrella-id: umbrella-id, repair-id: repair-id })
)

(define-read-only (get-technician-profile (technician principal))
    (map-get? technician-profiles { technician: technician })
)

(define-read-only (get-return-inspection (inspection-id uint))
    (map-get? return-inspections { inspection-id: inspection-id })
)

(define-read-only (get-replacement-order (order-id uint))
    (map-get? replacement-orders { order-id: order-id })
)

(define-read-only (get-inventory-alert (alert-id uint))
    (map-get? inventory-alerts { alert-id: alert-id })
)

(define-read-only (get-maintenance-stats)
    {
        total-requests: (- (var-get next-request-id) u1),
        total-repairs: (- (var-get next-repair-id) u1),
        total-maintenance-cost: (var-get total-maintenance-cost),
        active-technicians: (var-get active-technicians),
        total-inspections: (- (var-get next-inspection-id) u1),
        total-orders: (- (var-get next-order-id) u1)
    }
)

;; title: inventory-management-monitor
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

