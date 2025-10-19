;; Weather Comfort Rewards Contract
;; Token incentives for umbrella returns, weather station maintenance, and supporting pedestrian comfort

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u400))
(define-constant ERR_NOT_FOUND (err u401))
(define-constant ERR_INSUFFICIENT_BALANCE (err u402))
(define-constant ERR_INVALID_AMOUNT (err u403))
(define-constant ERR_ALREADY_CLAIMED (err u404))
(define-constant ERR_INVALID_ACTIVITY (err u405))

;; Reward activity types
(define-constant ACTIVITY_UMBRELLA_RETURN u1)
(define-constant ACTIVITY_WEATHER_MAINTENANCE u2)
(define-constant ACTIVITY_STATION_OPERATION u3)
(define-constant ACTIVITY_COMMUNITY_SUPPORT u4)
(define-constant ACTIVITY_DAMAGE_REPORT u5)

;; Reward tier constants
(define-constant TIER_BRONZE u1)
(define-constant TIER_SILVER u2)
(define-constant TIER_GOLD u3)
(define-constant TIER_PLATINUM u4)

;; Token amounts (in micro-tokens)
(define-constant RETURN_REWARD_BASE u100)
(define-constant MAINTENANCE_REWARD_BASE u500)
(define-constant OPERATION_REWARD_BASE u1000)
(define-constant SUPPORT_REWARD_BASE u250)
(define-constant REPORT_REWARD_BASE u50)

;; Data structures
(define-map user-balances
    { user: principal }
    {
        balance: uint,
        total-earned: uint,
        tier: uint,
        multiplier: uint,
        last-activity: uint,
        consecutive-days: uint
    }
)

(define-map reward-activities
    { activity-id: uint }
    {
        user: principal,
        activity-type: uint,
        description: (string-ascii 256),
        base-reward: uint,
        bonus-multiplier: uint,
        final-reward: uint,
        timestamp: uint,
        verified: bool,
        verified-by: (optional principal)
    }
)

(define-map seasonal-bonuses
    { season-id: uint }
    {
        name: (string-ascii 64),
        start-block: uint,
        end-block: uint,
        bonus-multiplier: uint,
        eligible-activities: (list 5 uint),
        total-distributed: uint,
        active: bool
    }
)

(define-map community-challenges
    { challenge-id: uint }
    {
        name: (string-ascii 128),
        description: (string-ascii 512),
        target-metric: uint,
        current-progress: uint,
        reward-pool: uint,
        start-block: uint,
        end-block: uint,
        completed: bool,
        participants: (list 100 principal)
    }
)

(define-map leaderboard-entries
    { user: principal, period: uint }
    {
        total-points: uint,
        activities-completed: uint,
        rank: uint,
        bonus-earned: uint
    }
)

(define-map reward-claims
    { claim-id: uint }
    {
        user: principal,
        claim-type: uint,
        amount: uint,
        claimed-at: uint,
        related-activity: (optional uint),
        bonus-applied: bool
    }
)

;; Global state
(define-data-var next-activity-id uint u1)
(define-data-var next-season-id uint u1)
(define-data-var next-challenge-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-tokens-distributed uint u0)
(define-data-var current-season uint u0)
(define-data-var community-reward-pool uint u10000000)

;; Initialize user account
(define-public (initialize-user)
    (begin
        (asserts! (is-none (map-get? user-balances { user: tx-sender })) ERR_ALREADY_CLAIMED)
        
        (map-set user-balances
            { user: tx-sender }
            {
                balance: u0,
                total-earned: u0,
                tier: TIER_BRONZE,
                multiplier: u100,
                last-activity: stacks-block-height,
                consecutive-days: u1
            }
        )
        
        (ok true)
    )
)

;; Record reward activity
(define-public (record-activity (activity-type uint) (description (string-ascii 256)) (verified bool))
    (let
        (
            (activity-id (var-get next-activity-id))
            (user-data (unwrap! (map-get? user-balances { user: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (and (>= activity-type ACTIVITY_UMBRELLA_RETURN) (<= activity-type ACTIVITY_DAMAGE_REPORT)) ERR_INVALID_ACTIVITY)
        (asserts! (> (len description) u0) ERR_INVALID_ACTIVITY)
        
        (let
            (
                (base-reward (get-base-reward-for-activity activity-type))
                (user-multiplier (get multiplier user-data))
                (seasonal-multiplier (get-current-seasonal-multiplier activity-type))
                (total-multiplier (/ (* user-multiplier seasonal-multiplier) u100))
                (final-reward (/ (* base-reward total-multiplier) u100))
            )
            
            ;; Record the activity
            (map-set reward-activities
                { activity-id: activity-id }
                {
                    user: tx-sender,
                    activity-type: activity-type,
                    description: description,
                    base-reward: base-reward,
                    bonus-multiplier: total-multiplier,
                    final-reward: final-reward,
                timestamp: stacks-block-height,
                    verified: verified,
                    verified-by: none
                }
            )
            
            ;; Update user account if verified
            (if verified
                (unwrap-panic (credit-user-reward tx-sender final-reward activity-id))
                false
            )
            
            (var-set next-activity-id (+ activity-id u1))
            (ok activity-id)
        )
    )
)

;; Verify pending activity (for activities requiring verification)
(define-public (verify-activity (activity-id uint))
    (let
        (
            (activity-data (unwrap! (map-get? reward-activities { activity-id: activity-id }) ERR_NOT_FOUND))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (not (get verified activity-data)) ERR_ALREADY_CLAIMED)
        
        ;; Update activity as verified
        (map-set reward-activities
            { activity-id: activity-id }
            (merge activity-data {
                verified: true,
                verified-by: (some tx-sender)
            })
        )
        
        ;; Credit the reward
        (unwrap-panic (credit-user-reward (get user activity-data) (get final-reward activity-data) activity-id))
        
        (ok true)
    )
)

;; Credit reward to user
(define-private (credit-user-reward (user principal) (amount uint) (activity-id uint))
    (let
        (
            (user-data (unwrap! (map-get? user-balances { user: user }) ERR_NOT_FOUND))
            (claim-id (var-get next-claim-id))
        )
        ;; Update user balance and stats
        (let
            (
                (new-balance (+ (get balance user-data) amount))
                (new-total-earned (+ (get total-earned user-data) amount))
                (new-tier (calculate-tier new-total-earned))
                (consecutive-bonus (calculate-consecutive-days-bonus user))
            )
            (map-set user-balances
                { user: user }
                (merge user-data {
                    balance: new-balance,
                    total-earned: new-total-earned,
                    tier: new-tier,
                    multiplier: (get-tier-multiplier new-tier),
                    last-activity: stacks-block-height,
                    consecutive-days: consecutive-bonus
                })
            )
        )
        
        ;; Record the claim
        (map-set reward-claims
            { claim-id: claim-id }
            {
                user: user,
                claim-type: u1,
                amount: amount,
                claimed-at: stacks-block-height,
                related-activity: (some activity-id),
                bonus-applied: true
            }
        )
        
        (var-set next-claim-id (+ claim-id u1))
        (var-set total-tokens-distributed (+ (var-get total-tokens-distributed) amount))
        
        (ok true)
    )
)

;; Create seasonal bonus
(define-public (create-seasonal-bonus (name (string-ascii 64)) (start-block uint) (end-block uint) 
                                     (bonus-multiplier uint) (eligible-activities (list 5 uint)))
    (let
        (
            (season-id (var-get next-season-id))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (> end-block start-block) ERR_INVALID_AMOUNT)
        (asserts! (and (>= bonus-multiplier u100) (<= bonus-multiplier u500)) ERR_INVALID_AMOUNT)
        
        (map-set seasonal-bonuses
            { season-id: season-id }
            {
                name: name,
                start-block: start-block,
                end-block: end-block,
                bonus-multiplier: bonus-multiplier,
                eligible-activities: eligible-activities,
                total-distributed: u0,
                active: true
            }
        )
        
        (var-set next-season-id (+ season-id u1))
        (ok season-id)
    )
)

;; Create community challenge
(define-public (create-community-challenge (name (string-ascii 128)) (description (string-ascii 512)) 
                                          (target-metric uint) (reward-pool uint) 
                                          (start-block uint) (end-block uint))
    (let
        (
            (challenge-id (var-get next-challenge-id))
        )
        (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
        (asserts! (> end-block start-block) ERR_INVALID_AMOUNT)
        (asserts! (> target-metric u0) ERR_INVALID_AMOUNT)
        (asserts! (> reward-pool u0) ERR_INVALID_AMOUNT)
        
        (map-set community-challenges
            { challenge-id: challenge-id }
            {
                name: name,
                description: description,
                target-metric: target-metric,
                current-progress: u0,
                reward-pool: reward-pool,
                start-block: start-block,
                end-block: end-block,
                completed: false,
                participants: (list)
            }
        )
        
        (var-set next-challenge-id (+ challenge-id u1))
        (ok challenge-id)
    )
)

;; Participate in community challenge
(define-public (join-community-challenge (challenge-id uint))
    (let
        (
            (challenge-data (unwrap! (map-get? community-challenges { challenge-id: challenge-id }) ERR_NOT_FOUND))
            (user-data (unwrap! (map-get? user-balances { user: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (and (>= stacks-block-height (get start-block challenge-data))
                      (<= stacks-block-height (get end-block challenge-data))) ERR_UNAUTHORIZED)
        (asserts! (not (get completed challenge-data)) ERR_ALREADY_CLAIMED)
        
        ;; Add user to participants list (simplified - would need proper list management)
        (map-set community-challenges
            { challenge-id: challenge-id }
            (merge challenge-data {
                participants: (unwrap! (as-max-len? (append (get participants challenge-data) tx-sender) u100) ERR_INVALID_AMOUNT)
            })
        )
        
        (ok true)
    )
)

;; Redeem tokens (placeholder for external integration)
(define-public (redeem-tokens (amount uint) (redemption-type uint))
    (let
        (
            (user-data (unwrap! (map-get? user-balances { user: tx-sender }) ERR_NOT_FOUND))
        )
        (asserts! (<= amount (get balance user-data)) ERR_INSUFFICIENT_BALANCE)
        (asserts! (> amount u0) ERR_INVALID_AMOUNT)
        
        ;; Deduct tokens from user balance
        (map-set user-balances
            { user: tx-sender }
            (merge user-data {
                balance: (- (get balance user-data) amount)
            })
        )
        
        (ok true)
    )
)

;; Helper functions
(define-private (get-base-reward-for-activity (activity-type uint))
    (if (is-eq activity-type ACTIVITY_UMBRELLA_RETURN)
        RETURN_REWARD_BASE
        (if (is-eq activity-type ACTIVITY_WEATHER_MAINTENANCE)
            MAINTENANCE_REWARD_BASE
            (if (is-eq activity-type ACTIVITY_STATION_OPERATION)
                OPERATION_REWARD_BASE
                (if (is-eq activity-type ACTIVITY_COMMUNITY_SUPPORT)
                    SUPPORT_REWARD_BASE
                    REPORT_REWARD_BASE))))
)

(define-private (get-tier-multiplier (tier uint))
    (if (is-eq tier TIER_BRONZE) u100
        (if (is-eq tier TIER_SILVER) u125
            (if (is-eq tier TIER_GOLD) u150
                u200)))
)

(define-private (calculate-tier (total-earned uint))
    (if (>= total-earned u100000) TIER_PLATINUM
        (if (>= total-earned u50000) TIER_GOLD
            (if (>= total-earned u10000) TIER_SILVER
                TIER_BRONZE)))
)

(define-private (get-current-seasonal-multiplier (activity-type uint))
    ;; Simplified - would check active seasons and eligible activities
    u100
)

(define-private (calculate-consecutive-days-bonus (user principal))
    ;; Simplified consecutive days calculation
    u1
)

;; Read-only functions
(define-read-only (get-user-balance (user principal))
    (map-get? user-balances { user: user })
)

(define-read-only (get-activity (activity-id uint))
    (map-get? reward-activities { activity-id: activity-id })
)

(define-read-only (get-seasonal-bonus (season-id uint))
    (map-get? seasonal-bonuses { season-id: season-id })
)

(define-read-only (get-community-challenge (challenge-id uint))
    (map-get? community-challenges { challenge-id: challenge-id })
)

(define-read-only (get-reward-claim (claim-id uint))
    (map-get? reward-claims { claim-id: claim-id })
)

(define-read-only (get-system-stats)
    {
        total-distributed: (var-get total-tokens-distributed),
        total-activities: (- (var-get next-activity-id) u1),
        active-seasons: (- (var-get next-season-id) u1),
        active-challenges: (- (var-get next-challenge-id) u1),
        reward-pool: (var-get community-reward-pool)
    }
)

;; title: weather-comfort-rewards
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

