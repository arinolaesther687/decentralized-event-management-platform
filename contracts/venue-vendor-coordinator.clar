;; Venue Vendor Coordinator Contract
;; Manages venue bookings, vendor services, scheduling, and payment processing
;; for decentralized event management platform

;; Error constants
(define-constant ERR-NOT-AUTHORIZED (err u401))
(define-constant ERR-VENUE-NOT-FOUND (err u404))
(define-constant ERR-VENDOR-NOT-FOUND (err u405))
(define-constant ERR-BOOKING-NOT-FOUND (err u406))
(define-constant ERR-INSUFFICIENT-PAYMENT (err u407))
(define-constant ERR-BOOKING-CONFLICT (err u408))
(define-constant ERR-INVALID-STATUS (err u409))
(define-constant ERR-CONTRACT-EXPIRED (err u410))
(define-constant ERR-SERVICE-NOT-COMPLETED (err u411))
(define-constant ERR-ALREADY-EXISTS (err u412))

;; Status constants
(define-constant STATUS-PENDING u0)
(define-constant STATUS-CONFIRMED u1)
(define-constant STATUS-IN-PROGRESS u2)
(define-constant STATUS-COMPLETED u3)
(define-constant STATUS-CANCELLED u4)
(define-constant STATUS-DISPUTED u5)

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var venue-id-nonce uint u0)
(define-data-var vendor-id-nonce uint u0)
(define-data-var booking-id-nonce uint u0)
(define-data-var service-id-nonce uint u0)

;; Venue registration data
(define-map venues
  { venue-id: uint }
  {
    owner: principal,
    name: (string-ascii 64),
    location: (string-ascii 128),
    capacity: uint,
    hourly-rate: uint,
    amenities: (list 10 (string-ascii 32)),
    available: bool,
    rating: uint,
    total-bookings: uint
  }
)

;; Vendor registration data
(define-map vendors
  { vendor-id: uint }
  {
    owner: principal,
    name: (string-ascii 64),
    service-type: (string-ascii 32),
    rate: uint,
    description: (string-ascii 256),
    available: bool,
    rating: uint,
    total-services: uint
  }
)

;; Booking records
(define-map bookings
  { booking-id: uint }
  {
    venue-id: uint,
    organizer: principal,
    event-name: (string-ascii 64),
    start-time: uint,
    end-time: uint,
    total-cost: uint,
    deposit: uint,
    status: uint,
    created-at: uint
  }
)

;; Vendor service assignments
(define-map vendor-services
  { service-id: uint }
  {
    booking-id: uint,
    vendor-id: uint,
    service-cost: uint,
    deposit: uint,
    status: uint,
    delivery-deadline: uint,
    created-at: uint
  }
)

;; Payment escrow tracking
(define-map escrow-balances
  { booking-id: uint }
  { total-escrowed: uint, released: uint }
)

;; Venue availability tracking
(define-map venue-availability
  { venue-id: uint, date-slot: uint }
  { available: bool }
)

;; Register a new venue
(define-public (register-venue 
  (name (string-ascii 64))
  (location (string-ascii 128))
  (capacity uint)
  (hourly-rate uint)
  (amenities (list 10 (string-ascii 32))))
  (let ((venue-id (+ (var-get venue-id-nonce) u1)))
    (map-set venues
      { venue-id: venue-id }
      {
        owner: tx-sender,
        name: name,
        location: location,
        capacity: capacity,
        hourly-rate: hourly-rate,
        amenities: amenities,
        available: true,
        rating: u0,
        total-bookings: u0
      }
    )
    (var-set venue-id-nonce venue-id)
    (ok venue-id)
  )
)

;; Register a new vendor
(define-public (register-vendor
  (name (string-ascii 64))
  (service-type (string-ascii 32))
  (rate uint)
  (description (string-ascii 256)))
  (let ((vendor-id (+ (var-get vendor-id-nonce) u1)))
    (map-set vendors
      { vendor-id: vendor-id }
      {
        owner: tx-sender,
        name: name,
        service-type: service-type,
        rate: rate,
        description: description,
        available: true,
        rating: u0,
        total-services: u0
      }
    )
    (var-set vendor-id-nonce vendor-id)
    (ok vendor-id)
  )
)

;; Create a venue booking
(define-public (create-booking
  (venue-id uint)
  (event-name (string-ascii 64))
  (start-time uint)
  (end-time uint))
  (let 
    (
      (booking-id (+ (var-get booking-id-nonce) u1))
      (venue-data (unwrap! (map-get? venues { venue-id: venue-id }) ERR-VENUE-NOT-FOUND))
      (duration (- end-time start-time))
      (total-cost (* duration (get hourly-rate venue-data)))
      (deposit (/ total-cost u2))
    )
    ;; Check venue availability
    (asserts! (get available venue-data) ERR-BOOKING-CONFLICT)
    (asserts! (get-venue-availability venue-id start-time) ERR-BOOKING-CONFLICT)
    
    ;; Create booking record
    (map-set bookings
      { booking-id: booking-id }
      {
        venue-id: venue-id,
        organizer: tx-sender,
        event-name: event-name,
        start-time: start-time,
        end-time: end-time,
        total-cost: total-cost,
        deposit: deposit,
        status: STATUS-PENDING,
        created-at: stacks-block-height
      }
    )
    
    ;; Mark venue slot as unavailable
    (map-set venue-availability
      { venue-id: venue-id, date-slot: start-time }
      { available: false }
    )
    
    ;; Initialize escrow balance
    (map-set escrow-balances
      { booking-id: booking-id }
      { total-escrowed: u0, released: u0 }
    )
    
    (var-set booking-id-nonce booking-id)
    (ok booking-id)
  )
)

;; Assign vendor service to a booking
(define-public (assign-vendor-service
  (booking-id uint)
  (vendor-id uint)
  (service-cost uint)
  (delivery-deadline uint))
  (let 
    (
      (service-id (+ (var-get service-id-nonce) u1))
      (booking-data (unwrap! (map-get? bookings { booking-id: booking-id }) ERR-BOOKING-NOT-FOUND))
      (vendor-data (unwrap! (map-get? vendors { vendor-id: vendor-id }) ERR-VENDOR-NOT-FOUND))
      (deposit (/ service-cost u4))
    )
    ;; Only booking organizer can assign vendors
    (asserts! (is-eq tx-sender (get organizer booking-data)) ERR-NOT-AUTHORIZED)
    (asserts! (get available vendor-data) ERR-VENDOR-NOT-FOUND)
    
    ;; Create vendor service assignment
    (map-set vendor-services
      { service-id: service-id }
      {
        booking-id: booking-id,
        vendor-id: vendor-id,
        service-cost: service-cost,
        deposit: deposit,
        status: STATUS-PENDING,
        delivery-deadline: delivery-deadline,
        created-at: stacks-block-height
      }
    )
    
    (var-set service-id-nonce service-id)
    (ok service-id)
  )
)

;; Process payment to escrow
(define-public (deposit-to-escrow (booking-id uint) (amount uint))
  (let 
    (
      (booking-data (unwrap! (map-get? bookings { booking-id: booking-id }) ERR-BOOKING-NOT-FOUND))
      (escrow-data (default-to { total-escrowed: u0, released: u0 } 
                               (map-get? escrow-balances { booking-id: booking-id })))
    )
    ;; Only organizer can deposit
    (asserts! (is-eq tx-sender (get organizer booking-data)) ERR-NOT-AUTHORIZED)
    
    ;; Transfer STX to contract (escrow)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update escrow balance
    (map-set escrow-balances
      { booking-id: booking-id }
      { 
        total-escrowed: (+ (get total-escrowed escrow-data) amount),
        released: (get released escrow-data)
      }
    )
    
    (ok true)
  )
)

;; Release payment from escrow
(define-public (release-escrow-payment
  (booking-id uint)
  (recipient principal)
  (amount uint))
  (let 
    (
      (booking-data (unwrap! (map-get? bookings { booking-id: booking-id }) ERR-BOOKING-NOT-FOUND))
      (escrow-data (unwrap! (map-get? escrow-balances { booking-id: booking-id }) ERR-BOOKING-NOT-FOUND))
    )
    ;; Only organizer or contract owner can release funds
    (asserts! (or (is-eq tx-sender (get organizer booking-data))
                  (is-eq tx-sender (var-get contract-owner))) ERR-NOT-AUTHORIZED)
    
    ;; Check sufficient escrow balance
    (asserts! (<= amount (- (get total-escrowed escrow-data) (get released escrow-data))) 
              ERR-INSUFFICIENT-PAYMENT)
    
    ;; Release payment
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    
    ;; Update released amount
    (map-set escrow-balances
      { booking-id: booking-id }
      {
        total-escrowed: (get total-escrowed escrow-data),
        released: (+ (get released escrow-data) amount)
      }
    )
    
    (ok true)
  )
)

;; Update booking status
(define-public (update-booking-status (booking-id uint) (new-status uint))
  (let ((booking-data (unwrap! (map-get? bookings { booking-id: booking-id }) ERR-BOOKING-NOT-FOUND)))
    (asserts! (or (is-eq tx-sender (get organizer booking-data))
                  (is-eq tx-sender (var-get contract-owner))) ERR-NOT-AUTHORIZED)
    
    (map-set bookings
      { booking-id: booking-id }
      (merge booking-data { status: new-status })
    )
    (ok true)
  )
)

;; Update vendor service status
(define-public (update-service-status (service-id uint) (new-status uint))
  (let ((service-data (unwrap! (map-get? vendor-services { service-id: service-id }) ERR-BOOKING-NOT-FOUND)))
    (let ((vendor-data (unwrap! (map-get? vendors { vendor-id: (get vendor-id service-data) }) ERR-VENDOR-NOT-FOUND)))
      (asserts! (or (is-eq tx-sender (get owner vendor-data))
                    (is-eq tx-sender (var-get contract-owner))) ERR-NOT-AUTHORIZED)
      
      (map-set vendor-services
        { service-id: service-id }
        (merge service-data { status: new-status })
      )
      (ok true)
    )
  )
)

;; Read-only functions
(define-read-only (get-venue-info (venue-id uint))
  (map-get? venues { venue-id: venue-id })
)

(define-read-only (get-vendor-info (vendor-id uint))
  (map-get? vendors { vendor-id: vendor-id })
)

(define-read-only (get-booking-info (booking-id uint))
  (map-get? bookings { booking-id: booking-id })
)

(define-read-only (get-service-info (service-id uint))
  (map-get? vendor-services { service-id: service-id })
)

(define-read-only (get-escrow-balance (booking-id uint))
  (map-get? escrow-balances { booking-id: booking-id })
)

(define-read-only (get-venue-availability (venue-id uint) (date-slot uint))
  (default-to true (get available (map-get? venue-availability { venue-id: venue-id, date-slot: date-slot })))
)

