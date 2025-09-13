;; QR Code-Based Instant Payment System
;; A smart contract for instant payments using QR codes on Stacks blockchain

;; Contract constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_INVALID_PAYMENT (err u101))
(define-constant ERR_INSUFFICIENT_BALANCE (err u102))
(define-constant ERR_PAYMENT_EXPIRED (err u103))
(define-constant ERR_PAYMENT_ALREADY_PROCESSED (err u104))
(define-constant ERR_INVALID_QR_CODE (err u105))
(define-constant ERR_MERCHANT_NOT_FOUND (err u106))
(define-constant ERR_PAYMENT_NOT_FOUND (err u107))

;; Data variables
(define-data-var payment-counter uint u0)
(define-data-var system-fee-percentage uint u250) ;; 2.5% fee (250/10000)

;; Data maps
(define-map merchants 
  { merchant-address: principal }
  {
    name: (string-ascii 100),
    active: bool,
    total-payments: uint,
    total-volume: uint
  }
)

(define-map payment-requests
  { qr-code-id: (string-ascii 64) }
  {
    merchant: principal,
    amount: uint,
    description: (string-ascii 200),
    created-at: uint,
    expires-at: uint,
    is-processed: bool,
    payment-id: uint
  }
)

(define-map processed-payments
  { payment-id: uint }
  {
    payer: principal,
    merchant: principal,
    amount: uint,
    fee: uint,
    qr-code-id: (string-ascii 64),
    processed-at: uint,
    transaction-hash: (buff 32)
  }
)

(define-map user-balances
  { user: principal }
  { balance: uint }
)

;; Private functions
(define-private (generate-payment-id)
  (let ((current-counter (var-get payment-counter)))
    (var-set payment-counter (+ current-counter u1))
    (+ current-counter u1)
  )
)

(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get system-fee-percentage)) u10000)
)

(define-private (is-qr-code-valid (qr-code-id (string-ascii 64)))
  (> (len qr-code-id) u0)
)

(define-private (generate-transaction-hash (payment-id uint) (payer principal))
  (keccak256 (concat 
    (concat (unwrap-panic (to-consensus-buff? payment-id)) 
            (unwrap-panic (to-consensus-buff? payer)))
    (unwrap-panic (to-consensus-buff? stx-liquid-supply))
  ))
)

;; Public functions

;; Register a merchant
(define-public (register-merchant (name (string-ascii 100)))
  (begin
    (map-set merchants
      { merchant-address: tx-sender }
      {
        name: name,
        active: true,
        total-payments: u0,
        total-volume: u0
      }
    )
    (ok true)
  )
)

;; Create a QR code payment request
(define-public (create-qr-payment-request 
  (qr-code-id (string-ascii 64))
  (amount uint)
  (description (string-ascii 200))
  (expiry-minutes uint)
)
  (let (
    (merchant-data (unwrap! (map-get? merchants { merchant-address: tx-sender }) ERR_MERCHANT_NOT_FOUND))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (expiry-time (+ current-time (* expiry-minutes u60))) ;; Convert minutes to seconds
    (payment-id (generate-payment-id))
  )
    (asserts! (is-qr-code-valid qr-code-id) ERR_INVALID_QR_CODE)
    (asserts! (> amount u0) ERR_INVALID_PAYMENT)
    (asserts! (get active merchant-data) ERR_UNAUTHORIZED)
    
    (map-set payment-requests
      { qr-code-id: qr-code-id }
      {
        merchant: tx-sender,
        amount: amount,
        description: description,
        created-at: current-time,
        expires-at: expiry-time,
        is-processed: false,
        payment-id: payment-id
      }
    )
    (ok { payment-id: payment-id, qr-code-id: qr-code-id })
  )
)

;; Process payment by scanning QR code
(define-public (process-qr-payment (qr-code-id (string-ascii 64)))
  (let (
    (payment-request (unwrap! (map-get? payment-requests { qr-code-id: qr-code-id }) ERR_PAYMENT_NOT_FOUND))
    (merchant (get merchant payment-request))
    (amount (get amount payment-request))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (fee (calculate-fee amount))
    (net-amount (- amount fee))
    (payment-id (get payment-id payment-request))
    (tx-hash (generate-transaction-hash payment-id tx-sender))
  )
    ;; Validate payment request
    (asserts! (not (get is-processed payment-request)) ERR_PAYMENT_ALREADY_PROCESSED)
    (asserts! (< current-time (get expires-at payment-request)) ERR_PAYMENT_EXPIRED)
    (asserts! (>= (stx-get-balance tx-sender) amount) ERR_INSUFFICIENT_BALANCE)
    
    ;; Process the payment
    (try! (stx-transfer? amount tx-sender merchant))
    
    ;; Mark payment as processed
    (map-set payment-requests
      { qr-code-id: qr-code-id }
      (merge payment-request { is-processed: true })
    )
    
    ;; Record the processed payment
    (map-set processed-payments
      { payment-id: payment-id }
      {
        payer: tx-sender,
        merchant: merchant,
        amount: amount,
        fee: fee,
        qr-code-id: qr-code-id,
        processed-at: current-time,
        transaction-hash: tx-hash
      }
    )
    
    ;; Update merchant stats
    (let ((merchant-data (unwrap-panic (map-get? merchants { merchant-address: merchant }))))
      (map-set merchants
        { merchant-address: merchant }
        (merge merchant-data {
          total-payments: (+ (get total-payments merchant-data) u1),
          total-volume: (+ (get total-volume merchant-data) amount)
        })
      )
    )
    
    (ok {
      payment-id: payment-id,
      amount-paid: amount,
      fee: fee,
      merchant: merchant,
      transaction-hash: tx-hash
    })
  )
)

;; Deposit funds to contract balance (for testing purposes)
(define-public (deposit-funds (amount uint))
  (let ((current-balance (default-to u0 (get balance (map-get? user-balances { user: tx-sender })))))
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set user-balances
      { user: tx-sender }
      { balance: (+ current-balance amount) }
    )
    (ok true)
  )
)

;; Withdraw funds from contract balance
(define-public (withdraw-funds (amount uint))
  (let ((current-balance (default-to u0 (get balance (map-get? user-balances { user: tx-sender })))))
    (asserts! (>= current-balance amount) ERR_INSUFFICIENT_BALANCE)
    (try! (as-contract (stx-transfer? amount tx-sender tx-sender)))
    (map-set user-balances
      { user: tx-sender }
      { balance: (- current-balance amount) }
    )
    (ok true)
  )
)

;; Cancel a payment request (merchant only)
(define-public (cancel-payment-request (qr-code-id (string-ascii 64)))
  (let ((payment-request (unwrap! (map-get? payment-requests { qr-code-id: qr-code-id }) ERR_PAYMENT_NOT_FOUND)))
    (asserts! (is-eq tx-sender (get merchant payment-request)) ERR_UNAUTHORIZED)
    (asserts! (not (get is-processed payment-request)) ERR_PAYMENT_ALREADY_PROCESSED)
    
    (map-delete payment-requests { qr-code-id: qr-code-id })
    (ok true)
  )
)

;; Update system fee (contract owner only)
(define-public (update-system-fee (new-fee-percentage uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-fee-percentage u1000) ERR_INVALID_PAYMENT) ;; Max 10% fee
    (var-set system-fee-percentage new-fee-percentage)
    (ok true)
  )
)

;; Read-only functions

;; Get merchant information
(define-read-only (get-merchant-info (merchant-address principal))
  (map-get? merchants { merchant-address: merchant-address })
)

;; Get payment request details
(define-read-only (get-payment-request (qr-code-id (string-ascii 64)))
  (map-get? payment-requests { qr-code-id: qr-code-id })
)

;; Get processed payment details
(define-read-only (get-payment-details (payment-id uint))
  (map-get? processed-payments { payment-id: payment-id })
)

;; Get user balance
(define-read-only (get-user-balance (user principal))
  (default-to u0 (get balance (map-get? user-balances { user: user })))
)

;; Get system fee percentage
(define-read-only (get-system-fee)
  (var-get system-fee-percentage)
)

;; Get payment counter
(define-read-only (get-payment-counter)
  (var-get payment-counter)
)

;; Validate QR code format
(define-read-only (validate-qr-code (qr-code-id (string-ascii 64)))
  (and 
    (> (len qr-code-id) u0)
    (<= (len qr-code-id) u64)
  )
)

;; Check if payment request is still valid
(define-read-only (is-payment-valid (qr-code-id (string-ascii 64)))
  (match (map-get? payment-requests { qr-code-id: qr-code-id })
    payment-request 
    (let ((current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1)))))
      (and 
        (not (get is-processed payment-request))
        (< current-time (get expires-at payment-request))
      )
    )
    false
  )
)