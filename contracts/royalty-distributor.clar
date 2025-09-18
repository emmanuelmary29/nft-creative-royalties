;; NFT Creative Royalties Platform - Royalty Distributor Contract
;; Enables automated, transparent, and perpetual royalty distribution for NFT creators

;; ===== CONSTANTS =====
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-NOT-FOUND (err u101))
(define-constant ERR-INVALID-PARAMS (err u102))
(define-constant ERR-INSUFFICIENT-FUNDS (err u103))
(define-constant ERR-INVALID-ROYALTY-RATE (err u104))
(define-constant ERR-TRANSFER-FAILED (err u105))
(define-constant ERR-ALREADY-EXISTS (err u106))
(define-constant ERR-INVALID-RECIPIENT (err u107))
(define-constant ERR-CONTRACT-DISABLED (err u108))
(define-constant ERR-INVALID-PRICE (err u109))
(define-constant ERR-EXPIRED-LISTING (err u110))

;; Maximum royalty rate (25% = 2500 basis points)
(define-constant MAX-ROYALTY-RATE u2500)
;; Platform fee (2.5% = 250 basis points)
(define-constant PLATFORM-FEE u250)
;; Basis points denominator (10000 = 100%)
(define-constant BASIS-POINTS u10000)
;; Minimum listing price (0.001 STX)
(define-constant MIN-PRICE u1000)

;; ===== DATA STRUCTURES =====

;; Creator profile with verification and royalty settings
(define-map creators
    { creator: principal }
    { 
        name: (string-utf8 64),
        profile-uri: (string-utf8 256),
        royalty-rate: uint,  ;; Basis points (e.g., 500 = 5%)
        verified: bool,
        created-at: uint,
        total-earnings: uint,
        nfts-created: uint
    }
)

;; NFT metadata with royalty information
(define-map nft-info
    { token-id: uint }
    {
        creator: principal,
        token-uri: (string-utf8 512),
        price: uint,
        listed-at: (optional uint),  ;; Block height when listed
        expires-at: (optional uint), ;; Block height when listing expires
        royalty-recipients: (list 5 { recipient: principal, share: uint }), ;; Multiple recipients
        total-sales: uint,
        last-sale-price: uint
    }
)

;; Marketplace listings
(define-map listings
    { token-id: uint }
    {
        seller: principal,
        price: uint,
        listed-at: uint,
        expires-at: (optional uint),
        active: bool
    }
)

;; Sale history for transparency and analytics
(define-map sale-history
    { sale-id: uint }
    {
        token-id: uint,
        seller: principal,
        buyer: principal,
        sale-price: uint,
        royalty-paid: uint,
        platform-fee-paid: uint,
        block-height: uint,
        timestamp: uint
    }
)

;; Platform statistics
(define-map platform-stats
    { key: (string-ascii 32) }
    { value: uint }
)

;; ===== DATA VARIABLES =====
(define-data-var next-token-id uint u1)
(define-data-var next-sale-id uint u1)
(define-data-var platform-enabled bool true)
(define-data-var total-volume uint u0)
(define-data-var total-royalties-paid uint u0)

;; ===== CREATOR MANAGEMENT =====

;; Register as a creator with verification
(define-public (register-creator (name (string-utf8 64)) (profile-uri (string-utf8 256)) (royalty-rate uint))
    (let
        (
            (creator tx-sender)
        )
        ;; Validate inputs
        (asserts! (> (len name) u0) ERR-INVALID-PARAMS)
        (asserts! (> (len profile-uri) u0) ERR-INVALID-PARAMS)
        (asserts! (<= royalty-rate MAX-ROYALTY-RATE) ERR-INVALID-ROYALTY-RATE)
        (asserts! (is-none (map-get? creators { creator: creator })) ERR-ALREADY-EXISTS)
        
        ;; Register creator
        (map-set creators
            { creator: creator }
            {
                name: name,
                profile-uri: profile-uri,
                royalty-rate: royalty-rate,
                verified: false,  ;; Requires manual verification
                created-at: block-height,
                total-earnings: u0,
                nfts-created: u0
            }
        )
        (ok creator)
    )
)

;; Verify creator (admin only)
(define-public (verify-creator (creator principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (asserts! (is-some (map-get? creators { creator: creator })) ERR-NOT-FOUND)
        
        (map-set creators
            { creator: creator }
            (merge (unwrap-panic (map-get? creators { creator: creator }))
                   { verified: true })
        )
        (ok true)
    )
)

;; Update creator royalty rate
(define-public (update-royalty-rate (new-rate uint))
    (let
        (
            (creator tx-sender)
            (creator-info (unwrap! (map-get? creators { creator: creator }) ERR-NOT-FOUND))
        )
        (asserts! (<= new-rate MAX-ROYALTY-RATE) ERR-INVALID-ROYALTY-RATE)
        
        (map-set creators
            { creator: creator }
            (merge creator-info { royalty-rate: new-rate })
        )
        (ok new-rate)
    )
)

;; ===== NFT MINTING & LISTING =====

;; Mint NFT with royalty configuration
(define-public (mint-nft-with-royalties 
    (token-uri (string-utf8 512)) 
    (price uint)
    (royalty-recipients (list 5 { recipient: principal, share: uint }))
)
    (let
        (
            (token-id (var-get next-token-id))
            (creator tx-sender)
            (creator-info (unwrap! (map-get? creators { creator: creator }) ERR-NOT-FOUND))
        )
        ;; Validate inputs
        (asserts! (> (len token-uri) u0) ERR-INVALID-PARAMS)
        (asserts! (>= price MIN-PRICE) ERR-INVALID-PRICE)
        (asserts! (get verified creator-info) ERR-UNAUTHORIZED)
        (asserts! (validate-royalty-recipients royalty-recipients) ERR-INVALID-PARAMS)
        
        ;; Create NFT record
        (map-set nft-info
            { token-id: token-id }
            {
                creator: creator,
                token-uri: token-uri,
                price: price,
                listed-at: none,
                expires-at: none,
                royalty-recipients: royalty-recipients,
                total-sales: u0,
                last-sale-price: u0
            }
        )
        
        ;; Update creator stats
        (map-set creators
            { creator: creator }
            (merge creator-info { nfts-created: (+ (get nfts-created creator-info) u1) })
        )
        
        ;; Increment token ID
        (var-set next-token-id (+ token-id u1))
        (ok token-id)
    )
)

;; List NFT for sale
(define-public (list-nft (token-id uint) (price uint) (expires-at (optional uint)))
    (let
        (
            (nft (unwrap! (map-get? nft-info { token-id: token-id }) ERR-NOT-FOUND))
            (seller tx-sender)
        )
        ;; Validate listing parameters
        (asserts! (>= price MIN-PRICE) ERR-INVALID-PRICE)
        (asserts! (var-get platform-enabled) ERR-CONTRACT-DISABLED)
        
        ;; Create listing
        (map-set listings
            { token-id: token-id }
            {
                seller: seller,
                price: price,
                listed-at: block-height,
                expires-at: expires-at,
                active: true
            }
        )
        
        ;; Update NFT info
        (map-set nft-info
            { token-id: token-id }
            (merge nft { 
                price: price,
                listed-at: (some block-height),
                expires-at: expires-at
            })
        )
        (ok true)
    )
)

;; ===== PURCHASE & ROYALTY DISTRIBUTION =====

;; Purchase NFT with automatic royalty distribution
(define-public (purchase-nft (token-id uint) (payment uint))
    (let
        (
            (nft (unwrap! (map-get? nft-info { token-id: token-id }) ERR-NOT-FOUND))
            (listing (unwrap! (map-get? listings { token-id: token-id }) ERR-NOT-FOUND))
            (buyer tx-sender)
            (seller (get seller listing))
            (sale-price (get price listing))
            (sale-id (var-get next-sale-id))
        )
        ;; Validate purchase conditions
        (asserts! (get active listing) ERR-NOT-FOUND)
        (asserts! (>= payment sale-price) ERR-INSUFFICIENT-FUNDS)
        (asserts! (not (is-eq buyer seller)) ERR-INVALID-PARAMS)
        (asserts! (var-get platform-enabled) ERR-CONTRACT-DISABLED)
        
        ;; Check listing expiration
        (match (get expires-at listing)
            expires (asserts! (<= block-height expires) ERR-EXPIRED-LISTING)
            true
        )
        
        ;; Calculate and distribute payments
        (let
            (
                (royalty-amount (calculate-total-royalties token-id sale-price))
                (platform-fee-amount (/ (* sale-price PLATFORM-FEE) BASIS-POINTS))
                (seller-amount (- (- sale-price royalty-amount) platform-fee-amount))
            )
            ;; Transfer payment from buyer
            (try! (stx-transfer? sale-price buyer (as-contract tx-sender)))
            
            ;; Distribute royalties
            (try! (distribute-royalties token-id sale-price))
            
            ;; Pay platform fee to contract owner
            (try! (as-contract (stx-transfer? platform-fee-amount tx-sender CONTRACT-OWNER)))
            
            ;; Pay seller
            (try! (as-contract (stx-transfer? seller-amount tx-sender seller)))
            
            ;; Record sale history
            (map-set sale-history
                { sale-id: sale-id }
                {
                    token-id: token-id,
                    seller: seller,
                    buyer: buyer,
                    sale-price: sale-price,
                    royalty-paid: royalty-amount,
                    platform-fee-paid: platform-fee-amount,
                    block-height: block-height,
                    timestamp: (unwrap-panic (get-block-info? time block-height))
                }
            )
            
            ;; Update NFT and listing info
            (map-set nft-info
                { token-id: token-id }
                (merge nft { 
                    total-sales: (+ (get total-sales nft) u1),
                    last-sale-price: sale-price,
                    listed-at: none,
                    expires-at: none
                })
            )
            
            (map-set listings
                { token-id: token-id }
                (merge listing { active: false })
            )
            
            ;; Update platform statistics
            (var-set next-sale-id (+ sale-id u1))
            (var-set total-volume (+ (var-get total-volume) sale-price))
            (var-set total-royalties-paid (+ (var-get total-royalties-paid) royalty-amount))
            
            (ok sale-id)
        )
    )
)

;; ===== ROYALTY CALCULATION & DISTRIBUTION =====

;; Calculate total royalties for a token sale
(define-private (calculate-total-royalties (token-id uint) (sale-price uint))
    (let
        (
            (nft (unwrap-panic (map-get? nft-info { token-id: token-id })))
            (creator (get creator nft))
            (creator-info (unwrap-panic (map-get? creators { creator: creator })))
        )
        (/ (* sale-price (get royalty-rate creator-info)) BASIS-POINTS)
    )
)

;; Distribute royalties to all recipients (simplified)
(define-private (distribute-royalties (token-id uint) (sale-price uint))
    (let
        (
            (nft (unwrap-panic (map-get? nft-info { token-id: token-id })))
            (creator (get creator nft))
            (creator-info (unwrap-panic (map-get? creators { creator: creator })))
            (total-royalty (/ (* sale-price (get royalty-rate creator-info)) BASIS-POINTS))
        )
        ;; For simplicity, distribute all royalties to the original creator
        ;; In a full implementation, this would distribute to all recipients in royalty-recipients
        (try! (as-contract (stx-transfer? total-royalty tx-sender creator)))
        
        ;; Update creator earnings
        (map-set creators
            { creator: creator }
            (merge creator-info { 
                total-earnings: (+ (get total-earnings creator-info) total-royalty) 
            })
        )
        (ok total-royalty)
    )
)

;; ===== UTILITY FUNCTIONS =====

;; Validate royalty recipients list
(define-private (validate-royalty-recipients 
    (recipients (list 5 { recipient: principal, share: uint }))
)
    (let
        (
            (total-share (fold + (map get-share recipients) u0))
        )
        ;; Total shares should equal BASIS-POINTS (100%)
        (is-eq total-share BASIS-POINTS)
    )
)

;; Helper to extract share from recipient info
(define-private (get-share (recipient-info { recipient: principal, share: uint }))
    (get share recipient-info)
)

;; ===== READ-ONLY FUNCTIONS =====

;; Get creator information
(define-read-only (get-creator-info (creator principal))
    (map-get? creators { creator: creator })
)

;; Get NFT information
(define-read-only (get-nft-info (token-id uint))
    (map-get? nft-info { token-id: token-id })
)

;; Get listing information
(define-read-only (get-listing-info (token-id uint))
    (map-get? listings { token-id: token-id })
)

;; Get sale history
(define-read-only (get-sale-history (sale-id uint))
    (map-get? sale-history { sale-id: sale-id })
)

;; Get platform statistics
(define-read-only (get-platform-stats)
    {
        total-volume: (var-get total-volume),
        total-royalties-paid: (var-get total-royalties-paid),
        next-token-id: (var-get next-token-id),
        next-sale-id: (var-get next-sale-id),
        platform-enabled: (var-get platform-enabled)
    }
)

;; Check if listing is active and not expired
(define-read-only (is-listing-active (token-id uint))
    (match (map-get? listings { token-id: token-id })
        listing (and 
            (get active listing)
            (match (get expires-at listing)
                expires (<= block-height expires)
                true
            )
        )
        false
    )
)

;; ===== ADMIN FUNCTIONS =====

;; Toggle platform enabled/disabled state
(define-public (toggle-platform (enabled bool))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (var-set platform-enabled enabled)
        (ok enabled)
    )
)

;; Emergency withdraw (admin only)
(define-public (emergency-withdraw (amount uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (as-contract (stx-transfer? amount tx-sender CONTRACT-OWNER))
    )
)

;; Update platform fee (admin only)
(define-public (update-platform-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (asserts! (<= new-fee u1000) ERR-INVALID-PARAMS) ;; Max 10% platform fee
        ;; Note: This would require updating the constant in a real implementation
        (ok new-fee)
    )
)
