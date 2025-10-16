;; Ticketing Revenue Distributor Contract
;; Manages event ticketing, sales, refunds, and automated revenue distribution
;; for decentralized event management platform

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-EVENT-NOT-FOUND (err u404))
(define-constant ERR-TICKET-NOT-FOUND (err u405))
(define-constant ERR-INSUFFICIENT-FUNDS (err u406))
(define-constant ERR-TICKET-SOLD-OUT (err u407))
(define-constant ERR-EVENT-CANCELLED (err u408))
(define-constant ERR-INVALID-PRICE (err u409))
(define-constant ERR-TRANSFER-FAILED (err u410))
(define-constant ERR-REFUND-NOT-ALLOWED (err u411))
(define-constant ERR-ALREADY-CLAIMED (err u412))

;; Status constants
(define-constant EVENT-STATUS-ACTIVE u0)
(define-constant EVENT-STATUS-SOLD-OUT u1)
(define-constant EVENT-STATUS-CANCELLED u2)
(define-constant EVENT-STATUS-COMPLETED u3)

(define-constant TICKET-STATUS-AVAILABLE u0)
(define-constant TICKET-STATUS-SOLD u1)
(define-constant TICKET-STATUS-USED u2)
(define-constant TICKET-STATUS-REFUNDED u3)

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var event-id-nonce uint u0)
(define-data-var ticket-id-nonce uint u0)
(define-data-var refund-id-nonce uint u0)

;; Event configuration
(define-map events
  { event-id: uint }
  {
    organizer: principal,
    event-name: (string-ascii 64),
    venue-address: (string-ascii 128),
    event-date: uint,
    total-tickets: uint,
    tickets-sold: uint,
    ticket-price: uint,
    status: uint,
    revenue-shares: (list 10 { recipient: principal, percentage: uint }),
    refund-policy: bool,
    created-at: uint
  }
)

;; Individual ticket records
(define-map tickets
  { ticket-id: uint }
  {
    event-id: uint,
    owner: (optional principal),
    seat-number: (optional uint),
    purchase-price: uint,
    status: uint,
    purchased-at: (optional uint),
    used-at: (optional uint)
  }
)

;; Revenue distribution tracking
(define-map revenue-distributions
  { event-id: uint, recipient: principal }
  { total-earned: uint, claimed: uint }
)

;; Refund requests
(define-map refund-requests
  { refund-id: uint }
  {
    ticket-id: uint,
    requester: principal,
    refund-amount: uint,
    reason: (string-ascii 128),
    status: uint,
    requested-at: uint
  }
)

;; Event financial summary
(define-map event-financials
  { event-id: uint }
  {
    total-revenue: uint,
    total-fees: uint,
    total-refunds: uint,
    distributions-made: uint
  }
)

;; Create a new event with ticketing configuration
(define-public (create-event
  (event-name (string-ascii 64))
  (venue-address (string-ascii 128))
  (event-date uint)
  (total-tickets uint)
  (ticket-price uint)
  (revenue-shares (list 10 { recipient: principal, percentage: uint }))
  (refund-policy bool))
  (let 
    (
      (event-id (+ (var-get event-id-nonce) u1))
      (total-percentage (fold + (map get-percentage revenue-shares) u0))
    )
    ;; Validate revenue shares total 100%
    (asserts! (is-eq total-percentage u100) ERR-INVALID-PRICE)
    (asserts! (> ticket-price u0) ERR-INVALID-PRICE)
    (asserts! (> total-tickets u0) ERR-INVALID-PRICE)
    
    ;; Create event record
    (map-set events
      { event-id: event-id }
      {
        organizer: tx-sender,
        event-name: event-name,
        venue-address: venue-address,
        event-date: event-date,
        total-tickets: total-tickets,
        tickets-sold: u0,
        ticket-price: ticket-price,
        status: EVENT-STATUS-ACTIVE,
        revenue-shares: revenue-shares,
        refund-policy: refund-policy,
        created-at: stacks-block-height
      }
    )
    
    ;; Initialize financial tracking
    (map-set event-financials
      { event-id: event-id }
      {
        total-revenue: u0,
        total-fees: u0,
        total-refunds: u0,
        distributions-made: u0
      }
    )
    
    ;; Initialize ticket creation counter
    (var-set ticket-id-nonce (+ (var-get ticket-id-nonce) total-tickets))
    
    (var-set event-id-nonce event-id)
    (ok event-id)
  )
)

;; Purchase tickets for an event
(define-public (purchase-ticket (event-id uint) (quantity uint))
  (let 
    (
      (event-data (unwrap! (map-get? events { event-id: event-id }) ERR-EVENT-NOT-FOUND))
      (available-tickets (- (get total-tickets event-data) (get tickets-sold event-data)))
      (total-cost (* quantity (get ticket-price event-data)))
      (transaction-fee (/ total-cost u50))
      (total-payment (+ total-cost transaction-fee))
    )
    ;; Check event is active and tickets available
    (asserts! (is-eq (get status event-data) EVENT-STATUS-ACTIVE) ERR-EVENT-CANCELLED)
    (asserts! (>= available-tickets quantity) ERR-TICKET-SOLD-OUT)
    
    ;; Process payment
    (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
    
    ;; Create ticket records for buyer
    (let ((current-ticket-id (var-get ticket-id-nonce)))
      (map-set tickets
        { ticket-id: current-ticket-id }
        {
          event-id: event-id,
          owner: (some tx-sender),
          seat-number: none,
          purchase-price: (get ticket-price event-data),
          status: TICKET-STATUS-SOLD,
          purchased-at: (some stacks-block-height),
          used-at: none
        }
      )
      (var-set ticket-id-nonce (+ current-ticket-id u1))
    )
    
    ;; Update event sold count
    (map-set events
      { event-id: event-id }
      (merge event-data { 
        tickets-sold: (+ (get tickets-sold event-data) quantity),
        status: (if (is-eq (+ (get tickets-sold event-data) quantity) (get total-tickets event-data))
                   EVENT-STATUS-SOLD-OUT
                   EVENT-STATUS-ACTIVE)
      })
    )
    
    ;; Update financial tracking
    (update-event-financials event-id total-cost transaction-fee u0)
    
    (ok true)
  )
)

;; Transfer ticket ownership
(define-public (transfer-ticket (ticket-id uint) (new-owner principal) (transfer-price uint))
  (let 
    (
      (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
      (current-owner (unwrap! (get owner ticket-data) ERR-NOT-AUTHORIZED))
    )
    ;; Only current owner can transfer
    (asserts! (is-eq tx-sender current-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status ticket-data) TICKET-STATUS-SOLD) ERR-TICKET-NOT-FOUND)
    
    ;; Process transfer payment if any
    (if (> transfer-price u0)
      (try! (stx-transfer? transfer-price new-owner current-owner))
      true
    )
    
    ;; Update ticket ownership
    (map-set tickets
      { ticket-id: ticket-id }
      (merge ticket-data { owner: (some new-owner) })
    )
    
    (ok true)
  )
)

;; Request ticket refund
(define-public (request-refund 
  (ticket-id uint)
  (reason (string-ascii 128)))
  (let 
    (
      (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
      (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) ERR-EVENT-NOT-FOUND))
      (refund-id (+ (var-get refund-id-nonce) u1))
      (ticket-owner (unwrap! (get owner ticket-data) ERR-NOT-AUTHORIZED))
    )
    ;; Only ticket owner can request refund
    (asserts! (is-eq tx-sender ticket-owner) ERR-NOT-AUTHORIZED)
    (asserts! (get refund-policy event-data) ERR-REFUND-NOT-ALLOWED)
    (asserts! (is-eq (get status ticket-data) TICKET-STATUS-SOLD) ERR-TICKET-NOT-FOUND)
    
    ;; Create refund request
    (map-set refund-requests
      { refund-id: refund-id }
      {
        ticket-id: ticket-id,
        requester: tx-sender,
        refund-amount: (get purchase-price ticket-data),
        reason: reason,
        status: u0,
        requested-at: stacks-block-height
      }
    )
    
    (var-set refund-id-nonce refund-id)
    (ok refund-id)
  )
)

;; Distribute revenue to stakeholders
(define-public (distribute-revenue (event-id uint))
  (let 
    (
      (event-data (unwrap! (map-get? events { event-id: event-id }) ERR-EVENT-NOT-FOUND))
      (financial-data (unwrap! (map-get? event-financials { event-id: event-id }) ERR-EVENT-NOT-FOUND))
      (available-revenue (- (get total-revenue financial-data) (get distributions-made financial-data)))
    )
    ;; Only organizer can trigger distribution
    (asserts! (is-eq tx-sender (get organizer event-data)) ERR-NOT-AUTHORIZED)
    (asserts! (> available-revenue u0) ERR-INSUFFICIENT-FUNDS)
    
    ;; Distribute to each recipient based on percentage
    (distribute-to-recipients event-id (get revenue-shares event-data) available-revenue)
    
    ;; Update distribution tracking
    (map-set event-financials
      { event-id: event-id }
      (merge financial-data {
        distributions-made: (get total-revenue financial-data)
      })
    )
    
    (ok true)
  )
)

;; Mark ticket as used (venue/organizer)
(define-public (use-ticket (ticket-id uint))
  (let 
    (
      (ticket-data (unwrap! (map-get? tickets { ticket-id: ticket-id }) ERR-TICKET-NOT-FOUND))
      (event-data (unwrap! (map-get? events { event-id: (get event-id ticket-data) }) ERR-EVENT-NOT-FOUND))
    )
    ;; Only organizer can mark tickets as used
    (asserts! (is-eq tx-sender (get organizer event-data)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status ticket-data) TICKET-STATUS-SOLD) ERR-TICKET-NOT-FOUND)
    
    ;; Update ticket status
    (map-set tickets
      { ticket-id: ticket-id }
      (merge ticket-data { 
        status: TICKET-STATUS-USED,
        used-at: (some stacks-block-height)
      })
    )
    
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-event-info (event-id uint))
  (map-get? events { event-id: event-id })
)

(define-read-only (get-ticket-info (ticket-id uint))
  (map-get? tickets { ticket-id: ticket-id })
)

(define-read-only (get-event-financials (event-id uint))
  (map-get? event-financials { event-id: event-id })
)

(define-read-only (get-refund-request (refund-id uint))
  (map-get? refund-requests { refund-id: refund-id })
)

(define-read-only (get-revenue-distribution (event-id uint) (recipient principal))
  (map-get? revenue-distributions { event-id: event-id, recipient: recipient })
)

;; Private helper functions
(define-private (get-percentage (share { recipient: principal, percentage: uint }))
  (get percentage share)
)


(define-private (update-event-financials (event-id uint) (revenue uint) (fees uint) (refunds uint))
  (let 
    (
      (current-data (default-to 
                      { total-revenue: u0, total-fees: u0, total-refunds: u0, distributions-made: u0 }
                      (map-get? event-financials { event-id: event-id })))
    )
    (map-set event-financials
      { event-id: event-id }
      {
        total-revenue: (+ (get total-revenue current-data) revenue),
        total-fees: (+ (get total-fees current-data) fees),
        total-refunds: (+ (get total-refunds current-data) refunds),
        distributions-made: (get distributions-made current-data)
      }
    )
    true
  )
)

(define-private (distribute-to-recipients 
  (event-id uint) 
  (recipients (list 10 { recipient: principal, percentage: uint }))
  (total-amount uint))
  (fold distribute-single-recipient recipients { event-id: event-id, amount: total-amount })
)

(define-private (distribute-single-recipient 
  (share { recipient: principal, percentage: uint })
  (context { event-id: uint, amount: uint }))
  (let 
    (
      (recipient (get recipient share))
      (percentage (get percentage share))
      (distribution-amount (/ (* (get amount context) percentage) u100))
      (event-id (get event-id context))
    )
    ;; Transfer payment to recipient
    (as-contract (stx-transfer? distribution-amount tx-sender recipient))
    
    ;; Update distribution tracking
    (let 
      (
        (current-dist (default-to { total-earned: u0, claimed: u0 }
                                   (map-get? revenue-distributions { event-id: event-id, recipient: recipient })))
      )
      (map-set revenue-distributions
        { event-id: event-id, recipient: recipient }
        {
          total-earned: (+ (get total-earned current-dist) distribution-amount),
          claimed: (+ (get claimed current-dist) distribution-amount)
        }
      )
    )
    
    context
  )
)

