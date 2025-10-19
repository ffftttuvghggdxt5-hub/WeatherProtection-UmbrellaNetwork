;; Umbrella Inventory Registry Contract
;; Track shared umbrellas with availability status, condition assessments, and return tracking

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_INVALID_CONDITION (err u102))
(define-constant ERR_ALREADY_EXISTS (err u103))
(define-constant ERR_INVALID_LOCATION (err u104))

;; Condition status constants
(define-constant CONDITION_EXCELLENT u1)
(define-constant CONDITION_GOOD u2)
(define-constant CONDITION_FAIR u3)
(define-constant CONDITION_POOR u4)
(define-constant CONDITION_DAMAGED u5)

;; Availability status constants
(define-constant STATUS_AVAILABLE u1)
(define-constant STATUS_IN_USE u2)
(define-constant STATUS_MAINTENANCE u3)
(define-constant STATUS_LOST u4)

;; Data structures
(define-map umbrellas 
    { umbrella-id: uint }
    {
        owner: principal,
        location-lat: int,
        location-lng: int,
        condition: uint,
        status: uint,
        last-updated: uint,
        total-uses: uint,
        current-user: (optional principal)
    }
)

(define-map user-rentals
    { user: principal }
    {
        current-umbrella: (optional uint),
        total-rentals: uint,
        successful-returns: uint
    }
)

(define-map location-inventory
    { location-lat: int, location-lng: int }
    {
        total-umbrellas: uint,
        available-umbrellas: uint
    }
)

;; Global counters
(define-data-var next-umbrella-id uint u1)
(define-data-var total-umbrellas uint u0)
(define-data-var total-available uint u0)

;; Register new umbrella
(define-public (register-umbrella (location-lat int) (location-lng int) (initial-condition uint))
    (let
        (
            (umbrella-id (var-get next-umbrella-id))
        )
        (asserts! (and (>= initial-condition CONDITION_EXCELLENT) (<= initial-condition CONDITION_DAMAGED)) ERR_INVALID_CONDITION)
        (asserts! (and (>= location-lat -90000000) (<= location-lat 90000000)) ERR_INVALID_LOCATION)
        (asserts! (and (>= location-lng -180000000) (<= location-lng 180000000)) ERR_INVALID_LOCATION)
        
        ;; Create umbrella record
        (map-set umbrellas
            { umbrella-id: umbrella-id }
            {
                owner: tx-sender,
                location-lat: location-lat,
                location-lng: location-lng,
                condition: initial-condition,
                status: STATUS_AVAILABLE,
                last-updated: stacks-block-height,
                total-uses: u0,
                current-user: none
            }
        )
        
        ;; Update location inventory
        (let
            (
                (current-location (map-get? location-inventory { location-lat: location-lat, location-lng: location-lng }))
            )
            (match current-location
                location-data
                (map-set location-inventory
                    { location-lat: location-lat, location-lng: location-lng }
                    {
                        total-umbrellas: (+ (get total-umbrellas location-data) u1),
                        available-umbrellas: (+ (get available-umbrellas location-data) u1)
                    }
                )
                (map-set location-inventory
                    { location-lat: location-lat, location-lng: location-lng }
                    {
                        total-umbrellas: u1,
                        available-umbrellas: u1
                    }
                )
            )
        )
        
        ;; Update global counters
        (var-set next-umbrella-id (+ umbrella-id u1))
        (var-set total-umbrellas (+ (var-get total-umbrellas) u1))
        (var-set total-available (+ (var-get total-available) u1))
        
        (ok umbrella-id)
    )
)

;; Borrow umbrella
(define-public (borrow-umbrella (umbrella-id uint))
    (let
        (
            (umbrella-data (unwrap! (map-get? umbrellas { umbrella-id: umbrella-id }) ERR_NOT_FOUND))
            (user-data (default-to { current-umbrella: none, total-rentals: u0, successful-returns: u0 }
                                   (map-get? user-rentals { user: tx-sender })))
        )
        (asserts! (is-eq (get status umbrella-data) STATUS_AVAILABLE) ERR_UNAUTHORIZED)
        (asserts! (is-none (get current-umbrella user-data)) ERR_UNAUTHORIZED)
        
        ;; Update umbrella status
        (map-set umbrellas
            { umbrella-id: umbrella-id }
            (merge umbrella-data {
                status: STATUS_IN_USE,
                current-user: (some tx-sender),
                last-updated: stacks-block-height,
                total-uses: (+ (get total-uses umbrella-data) u1)
            })
        )
        
        ;; Update user rental record
        (map-set user-rentals
            { user: tx-sender }
            {
                current-umbrella: (some umbrella-id),
                total-rentals: (+ (get total-rentals user-data) u1),
                successful-returns: (get successful-returns user-data)
            }
        )
        
        ;; Update location inventory
        (let
            (
                (location-data (unwrap! (map-get? location-inventory 
                    { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }) ERR_NOT_FOUND))
            )
            (map-set location-inventory
                { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }
                (merge location-data {
                    available-umbrellas: (- (get available-umbrellas location-data) u1)
                })
            )
        )
        
        ;; Update global counter
        (var-set total-available (- (var-get total-available) u1))
        
        (ok true)
    )
)

;; Return umbrella
(define-public (return-umbrella (umbrella-id uint) (return-lat int) (return-lng int) (return-condition uint))
    (let
        (
            (umbrella-data (unwrap! (map-get? umbrellas { umbrella-id: umbrella-id }) ERR_NOT_FOUND))
            (user-data (unwrap! (map-get? user-rentals { user: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq (get status umbrella-data) STATUS_IN_USE) ERR_UNAUTHORIZED)
        (asserts! (is-eq (get current-user umbrella-data) (some tx-sender)) ERR_UNAUTHORIZED)
        (asserts! (and (>= return-condition CONDITION_EXCELLENT) (<= return-condition CONDITION_DAMAGED)) ERR_INVALID_CONDITION)
        (asserts! (and (>= return-lat -90000000) (<= return-lat 90000000)) ERR_INVALID_LOCATION)
        (asserts! (and (>= return-lng -180000000) (<= return-lng 180000000)) ERR_INVALID_LOCATION)
        
        ;; Update umbrella with new location and condition
        (map-set umbrellas
            { umbrella-id: umbrella-id }
            (merge umbrella-data {
                location-lat: return-lat,
                location-lng: return-lng,
                condition: return-condition,
                status: (if (<= return-condition CONDITION_FAIR) STATUS_AVAILABLE STATUS_MAINTENANCE),
                current-user: none,
                last-updated: stacks-block-height
            })
        )
        
        ;; Update user rental record
        (map-set user-rentals
            { user: tx-sender }
            {
                current-umbrella: none,
                total-rentals: (get total-rentals user-data),
                successful-returns: (+ (get successful-returns user-data) u1)
            }
        )
        
        ;; Update location inventories (remove from old, add to new)
        (let
            (
                (old-location-data (map-get? location-inventory 
                    { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }))
                (new-location-data (map-get? location-inventory 
                    { location-lat: return-lat, location-lng: return-lng }))
            )
            ;; Update old location if it exists
            (match old-location-data
                old-data
                (if (and (is-eq (get location-lat umbrella-data) return-lat) (is-eq (get location-lng umbrella-data) return-lng))
                    ;; Same location - just update available count if umbrella is available
                    (map-set location-inventory
                        { location-lat: return-lat, location-lng: return-lng }
                        (merge old-data {
                            available-umbrellas: (if (<= return-condition CONDITION_FAIR) 
                                                   (+ (get available-umbrellas old-data) u1) 
                                                   (get available-umbrellas old-data))
                        })
                    )
                    ;; Different location - remove from old
                    (map-set location-inventory
                        { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }
                        (merge old-data {
                            total-umbrellas: (- (get total-umbrellas old-data) u1)
                        })
                    )
                )
                true
            )
            
            ;; Update new location if different from old
            (if (not (and (is-eq (get location-lat umbrella-data) return-lat) (is-eq (get location-lng umbrella-data) return-lng)))
                (match new-location-data
                    new-data
                    (map-set location-inventory
                        { location-lat: return-lat, location-lng: return-lng }
                        {
                            total-umbrellas: (+ (get total-umbrellas new-data) u1),
                            available-umbrellas: (if (<= return-condition CONDITION_FAIR) 
                                               (+ (get available-umbrellas new-data) u1) 
                                               (get available-umbrellas new-data))
                        }
                    )
                    (map-set location-inventory
                        { location-lat: return-lat, location-lng: return-lng }
                        {
                            total-umbrellas: u1,
                            available-umbrellas: (if (<= return-condition CONDITION_FAIR) u1 u0)
                        }
                    )
                )
                true
            )
        )
        
        ;; Update global available counter
        (if (<= return-condition CONDITION_FAIR)
            (var-set total-available (+ (var-get total-available) u1))
            true
        )
        
        (ok true)
    )
)

;; Update umbrella condition (maintenance function)
(define-public (update-condition (umbrella-id uint) (new-condition uint))
    (let
        (
            (umbrella-data (unwrap! (map-get? umbrellas { umbrella-id: umbrella-id }) ERR_NOT_FOUND))
        )
        (asserts! (or (is-eq tx-sender CONTRACT_OWNER) (is-eq tx-sender (get owner umbrella-data))) ERR_UNAUTHORIZED)
        (asserts! (and (>= new-condition CONDITION_EXCELLENT) (<= new-condition CONDITION_DAMAGED)) ERR_INVALID_CONDITION)
        
        ;; Update umbrella condition and status
        (let
            (
                (new-status (if (and (<= new-condition CONDITION_FAIR) (is-eq (get status umbrella-data) STATUS_MAINTENANCE))
                               STATUS_AVAILABLE
                               (get status umbrella-data)))
            )
            (map-set umbrellas
                { umbrella-id: umbrella-id }
                (merge umbrella-data {
                    condition: new-condition,
                    status: new-status,
                    last-updated: stacks-block-height
                })
            )
            
            ;; Update availability counters if status changed
            (if (and (is-eq (get status umbrella-data) STATUS_MAINTENANCE) (is-eq new-status STATUS_AVAILABLE))
                (begin
                    (var-set total-available (+ (var-get total-available) u1))
                    (let
                        (
                            (location-data (unwrap! (map-get? location-inventory 
                                { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }) ERR_NOT_FOUND))
                        )
                        (map-set location-inventory
                            { location-lat: (get location-lat umbrella-data), location-lng: (get location-lng umbrella-data) }
                            (merge location-data {
                                available-umbrellas: (+ (get available-umbrellas location-data) u1)
                            })
                        )
                    )
                )
                true
            )
        )
        
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-umbrella (umbrella-id uint))
    (map-get? umbrellas { umbrella-id: umbrella-id })
)

(define-read-only (get-user-rental (user principal))
    (map-get? user-rentals { user: user })
)

(define-read-only (get-location-inventory (location-lat int) (location-lng int))
    (map-get? location-inventory { location-lat: location-lat, location-lng: location-lng })
)

(define-read-only (get-total-stats)
    {
        total-umbrellas: (var-get total-umbrellas),
        total-available: (var-get total-available),
        next-id: (var-get next-umbrella-id)
    }
)

;; title: umbrella-inventory-registry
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

