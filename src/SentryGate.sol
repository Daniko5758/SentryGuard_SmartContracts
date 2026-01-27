// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {
    ReentrancyGuard
} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {
    SafeERC20
} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title SentryGate - Payment-gated onchain vault registry (Base)
/// @notice Stores encrypted document pointers (CID) + integrity hash. Access is gated by:
///         (1) active subscription OR (2) remaining upload credits.
contract SentryGate is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ========= Errors =========
    error NotAuthorizedToUpload();
    error EmptyCID();
    error InvalidPlan();
    error WrongETHAmount();
    error TokenNotSet();
    error ZeroAddress();

    // ========= Data =========
    struct Document {
        string ipfsCid; // CID of encrypted blob or JSON metadata on IPFS
        bytes32 docHash; // integrity hash (sha256/keccak of original or ciphertext)
        string docName; // optional (prefer encrypted)
        uint40 timestamp; // upload time
    }

    // ========= Storage =========
    mapping(address => Document[]) private _docs;

    //status revoked
    mapping(address => mapping(uint256 => bool)) public isRevoked;

    // Subscription
    mapping(address => uint256) public subscriptionExpiry;

    // Upload credits (slot packs)
    mapping(address => uint32) public uploadCredits;

    // Payment settings
    address public feeRecipient;

    // ETH pricing
    uint256 public subscriptionPriceWei; // price per period in wei (ETH)
    uint32 public subscriptionPeriod; // seconds per period
    uint256 public creditPackPriceWei; // price per pack in wei
    uint32 public creditPackAmount; // credits per pack

    // Optional ERC20 pricing (e.g. USDC)
    IERC20 public paymentToken; // token address (0 if ETH-only)
    uint256 public subscriptionPriceToken; // price per period in token units
    uint256 public creditPackPriceToken; // price per pack in token units

    // ========= Events =========
    event SubscriptionPaid(
        address indexed user,
        uint32 indexed periods,
        uint256 amount,
        uint256 newExpiry,
        address paymentAsset // address(0)=ETH else ERC20
    );

    event CreditsPurchased(
        address indexed user,
        uint32 indexed packs,
        uint32 creditsAdded,
        uint256 amount,
        uint32 newCreditBalance,
        address paymentAsset // address(0)=ETH else ERC20
    );

    event DocumentAdded(
        address indexed user,
        uint256 indexed index,
        string ipfsCid,
        bytes32 docHash,
        string docName,
        uint256 timestamp
    );
    event DocumentRevoked(
        address indexed user,
        uint256 indexed index,
        bool revoked
    );

    event FeeRecipientUpdated(
        address indexed oldRecipient,
        address indexed newRecipient
    );

    event SubscriptionPlanUpdated(
        uint256 priceWei,
        uint256 priceToken,
        uint32 periodSeconds
    );

    event CreditPackUpdated(
        uint256 priceWei,
        uint256 priceToken,
        uint32 creditsPerPack
    );

    event TokenUpdated(address indexed token);

    // ========= Constructor =========
    constructor(
        address _feeRecipient,
        uint256 _subscriptionPriceWei,
        uint32 _subscriptionPeriod,
        uint256 _creditPackPriceWei,
        uint32 _creditPackAmount,
        address _paymentToken, // optional (0 for ETH-only)
        uint256 _subscriptionPriceToken, // token price per period (ignored if token=0)
        uint256 _creditPackPriceToken // token price per pack (ignored if token=0)
    ) Ownable(msg.sender) {
        if (_feeRecipient == address(0)) revert ZeroAddress();
        if (_subscriptionPriceWei == 0 || _subscriptionPeriod == 0)
            revert InvalidPlan();
        if (_creditPackPriceWei == 0 || _creditPackAmount == 0)
            revert InvalidPlan();

        feeRecipient = _feeRecipient;

        subscriptionPriceWei = _subscriptionPriceWei;
        subscriptionPeriod = _subscriptionPeriod;

        creditPackPriceWei = _creditPackPriceWei;
        creditPackAmount = _creditPackAmount;

        paymentToken = IERC20(_paymentToken);
        subscriptionPriceToken = _subscriptionPriceToken;
        creditPackPriceToken = _creditPackPriceToken;
    }

    // ========= Modifiers =========
    modifier onlyUploader(address user) {
        if (!_hasUploadAccess(user)) revert NotAuthorizedToUpload();
        _;
    }

    // ========= Admin =========
    function setFeeRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        emit FeeRecipientUpdated(feeRecipient, newRecipient);
        feeRecipient = newRecipient;
    }

    function setPaymentToken(
        address token,
        uint256 newSubscriptionPriceToken,
        uint256 newCreditPackPriceToken
    ) external onlyOwner {
        // token can be zero (disable ERC20 payments)
        paymentToken = IERC20(token);
        subscriptionPriceToken = newSubscriptionPriceToken;
        creditPackPriceToken = newCreditPackPriceToken;
        emit TokenUpdated(token);
    }

    function setSubscriptionPlan(
        uint256 newPriceWei,
        uint256 newPriceToken,
        uint32 newPeriodSeconds
    ) external onlyOwner {
        if (newPriceWei == 0 || newPeriodSeconds == 0) revert InvalidPlan();
        subscriptionPriceWei = newPriceWei;
        subscriptionPriceToken = newPriceToken;
        subscriptionPeriod = newPeriodSeconds;

        emit SubscriptionPlanUpdated(
            newPriceWei,
            newPriceToken,
            newPeriodSeconds
        );
    }

    function setCreditPack(
        uint256 newPriceWei,
        uint256 newPriceToken,
        uint32 newCreditsPerPack
    ) external onlyOwner {
        if (newPriceWei == 0 || newCreditsPerPack == 0) revert InvalidPlan();
        creditPackPriceWei = newPriceWei;
        creditPackPriceToken = newPriceToken;
        creditPackAmount = newCreditsPerPack;

        emit CreditPackUpdated(newPriceWei, newPriceToken, newCreditsPerPack);
    }

    /// @notice Withdraw accumulated ETH to feeRecipient
    function withdrawETH() external onlyOwner nonReentrant {
        (bool ok, ) = feeRecipient.call{value: address(this).balance}("");
        require(ok, "WITHDRAW_FAILED");
    }

    /// @notice Withdraw accumulated ERC20 to feeRecipient
    function withdrawToken() external onlyOwner nonReentrant {
        address t = address(paymentToken);
        if (t == address(0)) revert TokenNotSet();
        uint256 bal = paymentToken.balanceOf(address(this));
        paymentToken.safeTransfer(feeRecipient, bal);
    }

    // ========= Payments =========
    function paySubscriptionETH(
        uint32 periods
    ) external payable nonReentrant returns (uint256 newExpiry) {
        if (periods == 0) revert InvalidPlan();

        uint256 required = subscriptionPriceWei * uint256(periods);
        if (msg.value != required) revert WrongETHAmount();

        newExpiry = _extendExpiry(msg.sender, periods);

        emit SubscriptionPaid(
            msg.sender,
            periods,
            msg.value,
            newExpiry,
            address(0)
        );
        (bool ok, ) = feeRecipient.call{value: msg.value}("");
        require(ok, "FEE_TRANSFER_FAILED");
    }

    function paySubscriptionToken(
        uint32 periods
    ) external nonReentrant returns (uint256 newExpiry) {
        if (periods == 0) revert InvalidPlan();
        address t = address(paymentToken);
        if (t == address(0)) revert TokenNotSet();
        if (subscriptionPriceToken == 0) revert InvalidPlan();

        uint256 amount = subscriptionPriceToken * uint256(periods);
        newExpiry = _extendExpiry(msg.sender, periods);

        paymentToken.safeTransferFrom(msg.sender, address(this), amount);

        emit SubscriptionPaid(msg.sender, periods, amount, newExpiry, t);
    }

    function buyCreditsETH(
        uint32 packs
    ) external payable nonReentrant returns (uint32 newBalance) {
        if (packs == 0) revert InvalidPlan();
        uint256 required = creditPackPriceWei * uint256(packs);
        if (msg.value != required) revert WrongETHAmount();

        uint32 added = creditPackAmount * packs;
        uploadCredits[msg.sender] += added;
        newBalance = uploadCredits[msg.sender];

        emit CreditsPurchased(
            msg.sender,
            packs,
            added,
            msg.value,
            newBalance,
            address(0)
        );
        (bool ok, ) = feeRecipient.call{value: msg.value}("");
        require(ok, "FEE_TRANSFER_FAILED");
    }

    function buyCreditsToken(
        uint32 packs
    ) external nonReentrant returns (uint32 newBalance) {
        if (packs == 0) revert InvalidPlan();
        address t = address(paymentToken);
        if (t == address(0)) revert TokenNotSet();
        if (creditPackPriceToken == 0) revert InvalidPlan();

        uint256 amount = creditPackPriceToken * uint256(packs);
        uint32 added = creditPackAmount * packs;

        uploadCredits[msg.sender] += added;
        newBalance = uploadCredits[msg.sender];

        paymentToken.safeTransferFrom(msg.sender, address(this), amount);

        emit CreditsPurchased(msg.sender, packs, added, amount, newBalance, t);
    }

    function _extendExpiry(
        address user,
        uint32 periods
    ) internal returns (uint256 newExpiry) {
        uint256 base = subscriptionExpiry[user];
        if (base < block.timestamp) base = block.timestamp;
        newExpiry = base + uint256(subscriptionPeriod) * uint256(periods);
        subscriptionExpiry[user] = newExpiry;
    }

    // ========= Vault =========
    /// @notice Add a document metadata pointer. Requires active subscription OR credits > 0.
    ///         If subscription inactive, will consume 1 credit.
    function addDocument(
        string calldata cid,
        bytes32 docHash,
        string calldata docName
    ) external onlyUploader(msg.sender) returns (uint256 index) {
        if (bytes(cid).length == 0) revert EmptyCID();

        // consume credit only if subscription not active
        if (!_isSubscriberActive(msg.sender)) {
            uploadCredits[msg.sender] -= 1;
        }

        index = _docs[msg.sender].length;
        _docs[msg.sender].push(
            Document({
                ipfsCid: cid,
                docHash: docHash,
                docName: docName,
                timestamp: uint40(block.timestamp)
            })
        );

        emit DocumentAdded(
            msg.sender,
            index,
            cid,
            docHash,
            docName,
            block.timestamp
        );
    }

    function revokeDocument(uint256 index) external {
        require(index < _docs[msg.sender].length, "INVALID_INDEX");
        if (!isRevoked[msg.sender][index]) {
            isRevoked[msg.sender][index] = true;
            emit DocumentRevoked(msg.sender, index, true);
        }
    }

    function unrevokeDocument(uint256 index) external {
        require(index < _docs[msg.sender].length, "INVALID_INDEX");
        if (isRevoked[msg.sender][index]) {
            isRevoked[msg.sender][index] = false;
            emit DocumentRevoked(msg.sender, index, false);
        }
    }

    // ========= Views (for FE/BE/x402 checks) =========
    function verifyPayment(
        address user
    ) external view returns (bool active, uint256 expiry) {
        expiry = subscriptionExpiry[user];
        active = block.timestamp < expiry;
    }

    /// @notice Single call view for backend gating (x402):
    /// activeSubscription OR credits>0
    function accessStatus(
        address user
    )
        external
        view
        returns (
            bool canUpload,
            bool subscriptionActive,
            uint256 expiry,
            uint32 credits
        )
    {
        expiry = subscriptionExpiry[user];
        subscriptionActive = block.timestamp < expiry;
        credits = uploadCredits[user];
        canUpload = subscriptionActive || credits > 0;
    }

    function getDocumentCount(address user) external view returns (uint256) {
        return _docs[user].length;
    }

    function getDocumentsWithStatus(
        address user,
        uint256 start,
        uint256 limit
    ) external view returns (Document[] memory docs, bool[] memory revoked) {
        uint256 len = _docs[user].length;
        if (start >= len) return (new Document[](0), new bool[](0));

        uint256 end = start + limit;
        if (end > len) end = len;

        docs = new Document[](end - start);
        revoked = new bool[](end - start);

        for (uint256 i = start; i < end; i++) {
            uint256 j = i - start;
            docs[j] = _docs[user][i];
            revoked[j] = isRevoked[user][i];
        }
    }

    // ========= Internals =========
    function _isSubscriberActive(address user) internal view returns (bool) {
        return block.timestamp < subscriptionExpiry[user];
    }

    function _hasUploadAccess(address user) internal view returns (bool) {
        return _isSubscriberActive(user) || uploadCredits[user] > 0;
    }

    receive() external payable {}
}
