;; Community Farming Tool Access NFT Contract
;; Enables borrowing of farming tools via time-bound access NFTs

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-params (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-tool-unavailable (err u106))
(define-constant err-expired (err u107))
(define-constant err-transfer-failed (err u108))
(define-constant err-invalid-duration (err u109))
(define-constant err-tool-in-use (err u110))

;; Data Variables
(define-data-var next-tool-id uint u1)
(define-data-var next-nft-id uint u1)

;; Tool Registry
(define-map tools
  { tool-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    description: (string-ascii 200),
    hourly-rate: uint,
    is-available: bool,
    total-earnings: uint,
    total-borrows: uint,
    created-at: uint
  }
)

;; Access NFT Data
(define-map access-nfts
  { nft-id: uint }
  {
    tool-id: uint,
    borrower: principal,
    start-time: uint,
    end-time: uint,
    rental-cost: uint,
    is-active: bool
  }
)

;; Borrowing History
(define-map borrowing-history
  { history-id: uint }
  {
    tool-id: uint,
    borrower: principal,
    borrow-time: uint,
    duration-hours: uint,
    cost-paid: uint,
    nft-id: uint
  }
)

;; Tool ownership lookup
(define-map owner-tools
  { owner: principal, tool-id: uint }
  { exists: bool }
)

;; Active rentals tracking
(define-map active-rentals
  { tool-id: uint }
  { nft-id: uint, borrower: principal }
)

;; NFT ownership
(define-map nft-owners
  { nft-id: uint }
  { owner: principal }
)

;; Pending withdrawals
(define-map pending-withdrawals
  { owner: principal }
  { amount: uint }
)

;; History counter
(define-data-var next-history-id uint u1)

;; Read-only functions

(define-read-only (get-tool-details (tool-id uint))
  (map-get? tools { tool-id: tool-id })
)

(define-read-only (get-nft-details (nft-id uint))
  (map-get? access-nfts { nft-id: nft-id })
)

(define-read-only (get-borrowing-record (history-id uint))
  (map-get? borrowing-history { history-id: history-id })
)

(define-read-only (is-tool-available (tool-id uint))
  (match (map-get? tools { tool-id: tool-id })
    tool-data (ok (get is-available tool-data))
    err-not-found
  )
)

(define-read-only (get-active-rental (tool-id uint))
  (map-get? active-rentals { tool-id: tool-id })
)

(define-read-only (check-tool-ownership (owner principal) (tool-id uint))
  (match (map-get? owner-tools { owner: owner, tool-id: tool-id })
    entry (ok (get exists entry))
    (ok false)
  )
)

(define-read-only (calculate-rental-cost (hourly-rate uint) (duration-hours uint))
  (ok (* hourly-rate duration-hours))
)

(define-read-only (get-nft-owner (nft-id uint))
  (map-get? nft-owners { nft-id: nft-id })
)

(define-read-only (get-pending-withdrawal (owner principal))
  (default-to { amount: u0 } (map-get? pending-withdrawals { owner: owner }))
)

(define-read-only (is-access-valid (nft-id uint) (current-time uint))
  (match (map-get? access-nfts { nft-id: nft-id })
    nft-data
      (ok (and 
        (get is-active nft-data)
        (>= current-time (get start-time nft-data))
        (<= current-time (get end-time nft-data))
      ))
    err-not-found
  )
)

(define-read-only (get-tool-statistics (tool-id uint))
  (match (map-get? tools { tool-id: tool-id })
    tool-data
      (ok {
        total-earnings: (get total-earnings tool-data),
        total-borrows: (get total-borrows tool-data),
        is-available: (get is-available tool-data),
        hourly-rate: (get hourly-rate tool-data)
      })
    err-not-found
  )
)

;; Public functions

(define-public (register-tool (name (string-ascii 50)) (description (string-ascii 200)) (hourly-rate uint))
  (let
    (
      (tool-id (var-get next-tool-id))
      (current-time stacks-block-height)
    )
    (asserts! (> hourly-rate u0) err-invalid-params)
    (asserts! (> (len name) u0) err-invalid-params)
    
    (map-set tools
      { tool-id: tool-id }
      {
        owner: tx-sender,
        name: name,
        description: description,
        hourly-rate: hourly-rate,
        is-available: true,
        total-earnings: u0,
        total-borrows: u0,
        created-at: current-time
      }
    )
    
    (map-set owner-tools
      { owner: tx-sender, tool-id: tool-id }
      { exists: true }
    )
    
    (var-set next-tool-id (+ tool-id u1))
    (ok tool-id)
  )
)

(define-public (update-tool-rate (tool-id uint) (new-rate uint))
  (let
    (
      (tool-data (unwrap! (map-get? tools { tool-id: tool-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner tool-data)) err-unauthorized)
    (asserts! (> new-rate u0) err-invalid-params)
    
    (map-set tools
      { tool-id: tool-id }
      (merge tool-data { hourly-rate: new-rate })
    )
    (ok true)
  )
)

(define-public (toggle-tool-availability (tool-id uint))
  (let
    (
      (tool-data (unwrap! (map-get? tools { tool-id: tool-id }) err-not-found))
      (current-availability (get is-available tool-data))
    )
    (asserts! (is-eq tx-sender (get owner tool-data)) err-unauthorized)
    
    ;; Cannot disable if tool is currently rented
    (asserts! (or current-availability (is-none (get-active-rental tool-id))) err-tool-in-use)
    
    (map-set tools
      { tool-id: tool-id }
      (merge tool-data { is-available: (not current-availability) })
    )
    (ok (not current-availability))
  )
)

(define-public (mint-access-nft (tool-id uint) (duration-hours uint))
  (let
    (
      (tool-data (unwrap! (map-get? tools { tool-id: tool-id }) err-not-found))
      (nft-id (var-get next-nft-id))
      (current-time stacks-block-height)
      (end-time (+ current-time duration-hours))
      (rental-cost (* (get hourly-rate tool-data) duration-hours))
      (tool-owner (get owner tool-data))
      (history-id (var-get next-history-id))
    )
    (asserts! (get is-available tool-data) err-tool-unavailable)
    (asserts! (> duration-hours u0) err-invalid-duration)
    (asserts! (is-none (get-active-rental tool-id)) err-tool-in-use)
    (asserts! (not (is-eq tx-sender tool-owner)) err-unauthorized)
    
    ;; Transfer payment to contract for escrow
    (unwrap! (stx-transfer? rental-cost tx-sender (as-contract tx-sender)) err-transfer-failed)
    
    ;; Create access NFT
    (map-set access-nfts
      { nft-id: nft-id }
      {
        tool-id: tool-id,
        borrower: tx-sender,
        start-time: current-time,
        end-time: end-time,
        rental-cost: rental-cost,
        is-active: true
      }
    )
    
    ;; Set NFT ownership
    (map-set nft-owners
      { nft-id: nft-id }
      { owner: tx-sender }
    )
    
    ;; Mark tool as rented
    (map-set active-rentals
      { tool-id: tool-id }
      { nft-id: nft-id, borrower: tx-sender }
    )
    
    ;; Update tool statistics
    (map-set tools
      { tool-id: tool-id }
      (merge tool-data {
        total-earnings: (+ (get total-earnings tool-data) rental-cost),
        total-borrows: (+ (get total-borrows tool-data) u1)
      })
    )
    
    ;; Record borrowing history
    (map-set borrowing-history
      { history-id: history-id }
      {
        tool-id: tool-id,
        borrower: tx-sender,
        borrow-time: current-time,
        duration-hours: duration-hours,
        cost-paid: rental-cost,
        nft-id: nft-id
      }
    )
    
    ;; Update pending withdrawals for tool owner
    (let
      (
        (current-pending (get amount (get-pending-withdrawal tool-owner)))
      )
      (map-set pending-withdrawals
        { owner: tool-owner }
        { amount: (+ current-pending rental-cost) }
      )
    )
    
    (var-set next-nft-id (+ nft-id u1))
    (var-set next-history-id (+ history-id u1))
    (ok nft-id)
  )
)

(define-public (return-tool (nft-id uint))
  (let
    (
      (nft-data (unwrap! (map-get? access-nfts { nft-id: nft-id }) err-not-found))
      (tool-id (get tool-id nft-data))
    )
    (asserts! (is-eq tx-sender (get borrower nft-data)) err-unauthorized)
    (asserts! (get is-active nft-data) err-expired)
    
    ;; Deactivate NFT
    (map-set access-nfts
      { nft-id: nft-id }
      (merge nft-data { is-active: false })
    )
    
    ;; Clear active rental
    (map-delete active-rentals { tool-id: tool-id })
    
    (ok true)
  )
)

(define-public (withdraw-earnings)
  (let
    (
      (pending (get-pending-withdrawal tx-sender))
      (amount (get amount pending))
    )
    (asserts! (> amount u0) err-insufficient-funds)
    
    ;; Transfer funds from contract to owner
    (unwrap! (as-contract (stx-transfer? amount tx-sender tx-sender)) err-transfer-failed)
    
    ;; Reset pending withdrawals
    (map-set pending-withdrawals
      { owner: tx-sender }
      { amount: u0 }
    )
    
    (ok amount)
  )
)

(define-public (expire-rental (nft-id uint))
  (let
    (
      (nft-data (unwrap! (map-get? access-nfts { nft-id: nft-id }) err-not-found))
      (current-time stacks-block-height)
      (tool-id (get tool-id nft-data))
    )
    (asserts! (> current-time (get end-time nft-data)) err-invalid-params)
    (asserts! (get is-active nft-data) err-expired)
    
    ;; Deactivate expired NFT
    (map-set access-nfts
      { nft-id: nft-id }
      (merge nft-data { is-active: false })
    )
    
    ;; Clear active rental
    (map-delete active-rentals { tool-id: tool-id })
    
    (ok true)
  )
)

(define-public (update-tool-description (tool-id uint) (new-description (string-ascii 200)))
  (let
    (
      (tool-data (unwrap! (map-get? tools { tool-id: tool-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner tool-data)) err-unauthorized)
    (asserts! (> (len new-description) u0) err-invalid-params)
    
    (map-set tools
      { tool-id: tool-id }
      (merge tool-data { description: new-description })
    )
    (ok true)
  )
)

(define-public (emergency-deactivate-tool (tool-id uint))
  (let
    (
      (tool-data (unwrap! (map-get? tools { tool-id: tool-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get owner tool-data)) err-unauthorized)
    
    (map-set tools
      { tool-id: tool-id }
      (merge tool-data { is-available: false })
    )
    (ok true)
  )
)

;; title: tool-access-nft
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

