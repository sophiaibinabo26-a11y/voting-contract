// SPDX-License-Identifier: MIT

pragma solidity ^0.8.20;

contract Voting {

    // ============
    // EVENTS
    // ============
    event VoterAuthorized(address indexed voter);
    event VoteCast(address indexed voter, uint indexed proposal);

    // ============
    // DATA STRUCTURES
    // ============
    struct Voter {
        uint weight;
        bool voted;
        address delegate;
        uint vote;
    }

    struct Proposal {
        bytes32 name;
        uint voteCount;
    }

    // ============
    // STATE VARIABLES
    // ============
    address public chairperson;
    uint public votingEnd;
    mapping(address => Voter) public voters;
    Proposal[] public proposals;

    // ============
    // MODIFIERS
    // ============
    modifier onlyChairperson() {
        require(
            msg.sender == chairperson,
            "Only chairperson allowed"
        );
        _;
    }

    modifier withinVotingPeriod() {
        require(
            block.timestamp <= votingEnd,
            "Voting period has ended"
        );
        _;
    }

    // ============
    // CONSTRUCTOR
    // ============
    constructor(
        string[] memory proposalNames,
        uint durationMinutes
    ) {
        require(
            proposalNames.length > 0,
            "Must provide at least one proposal"
        );
        require(
            proposalNames.length <= 20,
            "Too many proposals"
        );

        chairperson = msg.sender;
        voters[chairperson].weight = 1;
        votingEnd = block.timestamp + (durationMinutes * 1 minutes);

        for (uint i = 0; i < proposalNames.length; i++) {
            bytes memory nameBytes = bytes(proposalNames[i]);
            require(
                nameBytes.length <= 32,
                "Proposal name too long"
            );
            bytes32 nameBytes32;
            assembly {
                nameBytes32 := mload(add(nameBytes, 32))
            }
            proposals.push(
                Proposal({
                    name: nameBytes32,
                    voteCount: 0
                })
            );
        }
    }

    // ============
    // FUNCTIONS
    // ============
    function giveRightToVote(address voter) 
    public onlyChairperson {
        require(
            voter != address(0),
            "Invalid address"
        );
        require(
            !voters[voter].voted,
            "Voter already voted"
        );
        require(
            voters[voter].weight == 0,
            "Voter already authorized"
        );
        voters[voter].weight = 1;
        emit VoterAuthorized(voter);
    }

    function vote(uint proposal) 
    public withinVotingPeriod {
        Voter storage sender = voters[msg.sender];
        require(
            sender.weight != 0,
            "Has no right to vote"
        );
        require(
            !sender.voted,
            "Already voted"
        );
        require(
            proposal < proposals.length,
            "Invalid proposal"
        );
        sender.voted = true;
        sender.vote = proposal;
        proposals[proposal].voteCount += sender.weight;
        emit VoteCast(msg.sender, proposal);
    }

    function winningProposal() public view
    returns (uint winningProposal_) {
        require(
            proposals.length > 0,
            "No proposals exist"
        );
        uint winningVoteCount = 0;
        for (uint i = 0; i < proposals.length; i++) {
            if (proposals[i].voteCount > winningVoteCount) {
                winningVoteCount = proposals[i].voteCount;
                winningProposal_ = i;
            }
        }
    }

    function winnerName() public view
    returns (bytes32 winnerName_) {
        winnerName_ = proposals[winningProposal()].name;
    }

    function votingStatus() public view
    returns (bool isActive) {
        return block.timestamp <= votingEnd;
    }
}
