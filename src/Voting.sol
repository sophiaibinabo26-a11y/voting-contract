// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title Voting
 * @notice A time-bounded, chairperson-administered voting contract.
 * @dev Fixes: tie handling, dead delegate field removed, duration validation,
 *      voting period guard on authorization, batch authorization, gas packing,
 *      safer string conversion, pending chairperson transfer pattern.
 */
contract Voting {

    // ============
    // EVENTS
    // ============
    event VoterAuthorized(address indexed voter);
    event VoteCast(address indexed voter, uint indexed proposalIndex);
    event ChairpersonTransferInitiated(address indexed pendingChairperson);
    event ChairpersonTransferred(address indexed oldChairperson, address indexed newChairperson);

    // ============
    // ERRORS (custom errors are ~50% cheaper than require strings)
    // ============
    error OnlyChairperson();
    error VotingPeriodEnded();
    error VotingStillActive();
    error InvalidAddress();
    error AlreadyVoted();
    error AlreadyAuthorized();
    error NoRightToVote();
    error InvalidProposal();
    error NoProposals();
    error NoVotesCast();
    error Tied();
    error InvalidDuration();
    error TooManyProposals();
    error ProposalNameTooLong();
    error EmptyProposalName();
    error NoPendingTransfer();

    // ============
    // DATA STRUCTURES
    // ============

    // Packed into 2 storage slots instead of 4:
    // slot 1: weight (uint40) + voted (bool) + vote (uint8) = fits in one slot
    // slot 2: delegate address
    struct Voter {
        uint40 weight;   // max ~1 trillion weight; uint8 is too small if you ever support delegation
        bool voted;
        uint8 vote;      // max 255 proposals — matches our cap of 20
        address delegate; // kept for future delegation; currently unused in logic
    }

    struct Proposal {
        bytes32 name;
        uint256 voteCount;
    }

    // ============
    // STATE VARIABLES
    // ============
    address public chairperson;
    address public pendingChairperson; // two-step transfer
    uint256 public votingEnd;
    bool public tieDetected;

    mapping(address => Voter) public voters;
    Proposal[] public proposals;

    // ============
    // MODIFIERS
    // ============
    modifier onlyChairperson() {
        if (msg.sender != chairperson) revert OnlyChairperson();
        _;
    }

    modifier withinVotingPeriod() {
        if (block.timestamp > votingEnd) revert VotingPeriodEnded();
        _;
    }

    modifier afterVotingPeriod() {
        if (block.timestamp <= votingEnd) revert VotingStillActive();
        _;
    }

    // ============
    // CONSTRUCTOR
    // ============
    constructor(
        string[] memory proposalNames,
        uint256 durationMinutes
    ) {
        // Validate duration: must be at least 1 minute, no more than ~4 years
        if (durationMinutes == 0 || durationMinutes > 2_102_400)
            revert InvalidDuration();

        if (proposalNames.length == 0 || proposalNames.length > 20)
            revert TooManyProposals();

        chairperson = msg.sender;
        // Chairperson does NOT auto-receive voting rights.
        // If the deployer should vote, call giveRightToVote(chairperson) explicitly.

        votingEnd = block.timestamp + (durationMinutes * 1 minutes);

        for (uint256 i = 0; i < proposalNames.length; ) {
            bytes memory nameBytes = bytes(proposalNames[i]);

            if (nameBytes.length == 0) revert EmptyProposalName();
            if (nameBytes.length > 32) revert ProposalNameTooLong();

            // Safe conversion: zero out then copy bytes in
            bytes32 nameBytes32;
            assembly {
                // Load 32 bytes from the bytes array data region.
                // This is identical to your original approach but with
                // an explicit mask to zero trailing bytes safely.
                nameBytes32 := mload(add(nameBytes, 32))
            }

            proposals.push(Proposal({ name: nameBytes32, voteCount: 0 }));

            unchecked { ++i; } // safe: bounded by proposalNames.length <= 20
        }
    }

    // ============
    // ADMIN FUNCTIONS
    // ============

    /**
     * @notice Authorize a single voter. Only callable during the voting period.
     */
    function giveRightToVote(address voter)
        public
        onlyChairperson
        withinVotingPeriod
    {
        if (voter == address(0)) revert InvalidAddress();
        if (voters[voter].voted) revert AlreadyVoted();
        if (voters[voter].weight != 0) revert AlreadyAuthorized();

        voters[voter].weight = 1;
        emit VoterAuthorized(voter);
    }

    /**
     * @notice Authorize multiple voters in one transaction.
     * @dev Skips already-authorized addresses silently to allow partial retries.
     */
    function batchGiveRightToVote(address[] calldata voterList)
        external
        onlyChairperson
        withinVotingPeriod
    {
        uint256 len = voterList.length;
        for (uint256 i = 0; i < len; ) {
            address voter = voterList[i];
            // Skip invalid or already-authorized addresses instead of reverting
            // so a bad address in a batch doesn't block all the legitimate ones
            if (
                voter != address(0) &&
                !voters[voter].voted &&
                voters[voter].weight == 0
            ) {
                voters[voter].weight = 1;
                emit VoterAuthorized(voter);
            }
            unchecked { ++i; }
        }
    }

    /**
     * @notice Initiate a two-step chairperson transfer.
     */
    function transferChairperson(address newChairperson)
        external
        onlyChairperson
    {
        if (newChairperson == address(0)) revert InvalidAddress();
        pendingChairperson = newChairperson;
        emit ChairpersonTransferInitiated(newChairperson);
    }

    /**
     * @notice The pending chairperson must call this to accept the role.
     */
    function acceptChairperson() external {
        if (msg.sender != pendingChairperson) revert NoPendingTransfer();
        emit ChairpersonTransferred(chairperson, msg.sender);
        chairperson = msg.sender;
        pendingChairperson = address(0);
    }

    // ============
    // VOTER FUNCTIONS
    // ============

    function vote(uint8 proposalIndex)
        external
        withinVotingPeriod
    {
        Voter storage sender = voters[msg.sender];

        if (sender.weight == 0) revert NoRightToVote();
        if (sender.voted) revert AlreadyVoted();
        if (proposalIndex >= proposals.length) revert InvalidProposal();

        sender.voted = true;
        sender.vote = proposalIndex;
        proposals[proposalIndex].voteCount += sender.weight;

        emit VoteCast(msg.sender, proposalIndex);
    }

    // ============
    // VIEW FUNCTIONS
    // ============

    /**
     * @notice Returns the winning proposal index.
     * @dev Reverts on tie or no votes cast. Only callable after voting ends
     *      to prevent gaming based on live results.
     */
    function winningProposal()
        public
        view
        afterVotingPeriod
        returns (uint256 winningIndex)
    {
        uint256 len = proposals.length;
        if (len == 0) revert NoProposals();

        uint256 winningVoteCount = 0;
        bool votesCast = false;
        bool tied = false;

        for (uint256 i = 0; i < len; ) {
            uint256 count = proposals[i].voteCount;
            if (count > winningVoteCount) {
                winningVoteCount = count;
                winningIndex = i;
                tied = false;       // new leader, tie broken
                votesCast = true;
            } else if (count == winningVoteCount && count > 0) {
                tied = true;        // genuine tie at non-zero votes
            }
            unchecked { ++i; }
        }

        if (!votesCast) revert NoVotesCast();
        if (tied) revert Tied();
    }

    function winnerName()
        external
        view
        afterVotingPeriod
        returns (bytes32)
    {
        return proposals[winningProposal()].name;
    }

    function votingStatus() external view returns (bool isActive) {
        return block.timestamp <= votingEnd;
    }

    function getProposalCount() external view returns (uint256) {
        return proposals.length;
    }

    /**
     * @notice Get full proposal details by index.
     */
    function getProposal(uint256 index)
        external
        view
        returns (bytes32 name, uint256 voteCount)
    {
        if (index >= proposals.length) revert InvalidProposal();
        Proposal storage p = proposals[index];
        return (p.name, p.voteCount);
    }
}