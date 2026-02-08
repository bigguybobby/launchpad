// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title Launchpad — Token presale with whitelist, public sale, vesting & refunds
interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

contract Launchpad {
    enum Phase { None, Whitelist, Public, Ended, Failed }

    IERC20 public token;
    address public owner;
    uint256 public price;           // wei per token
    uint256 public hardCap;         // max ETH to raise
    uint256 public softCap;         // min ETH or refund
    uint256 public maxPerUser;      // max ETH per user
    uint256 public totalRaised;
    uint256 public totalTokensSold;
    uint256 public startTime;
    uint256 public whitelistDuration;
    uint256 public publicDuration;
    uint256 public vestingDuration;

    mapping(address => bool) public whitelisted;
    mapping(address => uint256) public contributions;
    mapping(address => uint256) public tokensBought;
    mapping(address => uint256) public tokensClaimed;
    bool public finalized;

    event Contributed(address indexed user, uint256 eth, uint256 tokens);
    event Claimed(address indexed user, uint256 tokens);
    event Refunded(address indexed user, uint256 eth);
    event Finalized(bool success);

    modifier onlyOwner() { require(msg.sender == owner, "not owner"); _; }

    constructor(
        address _token, uint256 _price, uint256 _hardCap, uint256 _softCap,
        uint256 _maxPerUser, uint256 _whitelistDur, uint256 _publicDur, uint256 _vestingDur
    ) {
        require(_token != address(0), "zero token");
        require(_price > 0, "zero price");
        require(_hardCap > 0 && _softCap > 0 && _softCap <= _hardCap, "invalid caps");
        require(_maxPerUser > 0, "zero max");
        token = IERC20(_token);
        owner = msg.sender;
        price = _price;
        hardCap = _hardCap;
        softCap = _softCap;
        maxPerUser = _maxPerUser;
        whitelistDuration = _whitelistDur;
        publicDuration = _publicDur;
        vestingDuration = _vestingDur;
    }

    function start() external onlyOwner {
        require(startTime == 0, "already started");
        startTime = block.timestamp;
    }

    function phase() public view returns (Phase) {
        if (startTime == 0) return Phase.None;
        if (finalized && totalRaised < softCap) return Phase.Failed;
        if (finalized) return Phase.Ended;
        if (block.timestamp < startTime + whitelistDuration) return Phase.Whitelist;
        if (block.timestamp < startTime + whitelistDuration + publicDuration) return Phase.Public;
        return Phase.Ended;
    }

    function contribute() external payable {
        Phase p = phase();
        require(p == Phase.Whitelist || p == Phase.Public, "not active");
        if (p == Phase.Whitelist) require(whitelisted[msg.sender], "not whitelisted");
        require(msg.value > 0, "zero value");
        require(contributions[msg.sender] + msg.value <= maxPerUser, "exceeds max");
        require(totalRaised + msg.value <= hardCap, "exceeds cap");

        uint256 tokens = (msg.value * 1e18) / price;
        contributions[msg.sender] += msg.value;
        tokensBought[msg.sender] += tokens;
        totalRaised += msg.value;
        totalTokensSold += tokens;

        emit Contributed(msg.sender, msg.value, tokens);
    }

    function claim() external {
        require(finalized, "not finalized");
        require(totalRaised >= softCap, "failed");
        uint256 bought = tokensBought[msg.sender];
        require(bought > 0, "nothing to claim");

        uint256 vested = _vestedAmount(msg.sender);
        uint256 claimable = vested - tokensClaimed[msg.sender];
        require(claimable > 0, "nothing vested");

        tokensClaimed[msg.sender] += claimable;
        require(token.transfer(msg.sender, claimable), "transfer failed");
        emit Claimed(msg.sender, claimable);
    }

    function refund() external {
        require(finalized && totalRaised < softCap, "not refundable");
        uint256 amount = contributions[msg.sender];
        require(amount > 0, "nothing to refund");
        contributions[msg.sender] = 0;
        tokensBought[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amount}("");
        require(ok, "refund failed");
        emit Refunded(msg.sender, amount);
    }

    function finalize() external onlyOwner {
        require(!finalized, "already finalized");
        require(startTime > 0, "not started");
        require(
            block.timestamp >= startTime + whitelistDuration + publicDuration || totalRaised >= hardCap,
            "not ended"
        );
        finalized = true;

        if (totalRaised >= softCap) {
            (bool ok,) = owner.call{value: totalRaised}("");
            require(ok, "withdraw failed");
        }
        emit Finalized(totalRaised >= softCap);
    }

    function _vestedAmount(address _user) internal view returns (uint256) {
        uint256 bought = tokensBought[_user];
        if (vestingDuration == 0) return bought;
        uint256 saleEnd = startTime + whitelistDuration + publicDuration;
        if (block.timestamp <= saleEnd) return 0;
        uint256 elapsed = block.timestamp - saleEnd;
        if (elapsed >= vestingDuration) return bought;
        return (bought * elapsed) / vestingDuration;
    }

    // ─── Admin ───────────────────────────────────────────────────────
    function addWhitelist(address[] calldata _users) external onlyOwner {
        for (uint256 i; i < _users.length; i++) whitelisted[_users[i]] = true;
    }

    function removeWhitelist(address[] calldata _users) external onlyOwner {
        for (uint256 i; i < _users.length; i++) whitelisted[_users[i]] = false;
    }

    function timeLeft() external view returns (uint256) {
        if (startTime == 0) return 0;
        uint256 end = startTime + whitelistDuration + publicDuration;
        if (block.timestamp >= end) return 0;
        return end - block.timestamp;
    }
}
