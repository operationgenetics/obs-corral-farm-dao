'use strict';

const { decodeCorralLog } = require('./events');

/**
 * In-memory projection of corral governance events into an API-shaped view.
 * Folds ProposalCreated / Voted / ProposalFinalized in arrival order and maps
 * the on-chain finalize event to the API `status` field.
 */
class ProposalStore {
  constructor() {
    /** @type {Map<string, object>} proposal id (decimal string) -> API record */
    this.proposals = new Map();
    /** @type {Map<string, Map<string, object>>} proposal id -> deduped votes */
    this.votes = new Map();
    /** @type {Set<string>} processed log keys, so replaying a log is a no-op */
    this.processed = new Set();
  }

  static _logKey(log) {
    return `${log.transactionHash || 'unknown'}:${log.logIndex ?? 0}`;
  }

  _blank(id) {
    return {
      id,
      proposer: null,
      category: null,
      budgetOBS: '0',
      deadline: '0',
      status: 'open',
      passed: null,
      forVotes: '0',
      againstVotes: '0',
      quorum: null,
      votes: [],
      finalizedAt: null,
    };
  }

  /** Decode and apply a log; returns the decoded event or null if ignored. */
  applyLog(log, options = {}) {
    const key = ProposalStore._logKey(log);
    if (this.processed.has(key)) return null;

    const event = decodeCorralLog(log, options);
    if (!event) return null;
    this.processed.add(key);

    let proposal = this.proposals.get(event.id);

    switch (event.name) {
      case 'ProposalCreated': {
        proposal = this._blank(event.id);
        proposal.proposer = event.proposer;
        proposal.category = Number(event.category);
        proposal.budgetOBS = event.budgetOBS.toString();
        proposal.deadline = event.deadline.toString();
        this.proposals.set(event.id, proposal);
        this.votes.set(event.id, new Map());
        break;
      }

      case 'Voted': {
        if (!proposal) break; // log arrived before its ProposalCreated; ignore
        const seen = this.votes.get(event.id);
        const voteKey = `${event.transactionHash || ''}:${event.logIndex ?? ''}`;
        if (!seen.has(voteKey)) {
          const vote = {
            voter: event.voter,
            support: event.support,
            weight: event.weight.toString(),
          };
          seen.set(voteKey, vote);
          proposal.votes.push(vote);
          const field = event.support ? 'forVotes' : 'againstVotes';
          proposal[field] = (BigInt(proposal[field]) + event.weight).toString();
        }
        break;
      }

      case 'ProposalFinalized': {
        // Finalize is the lifecycle transition the API must reflect.
        if (!proposal) {
          proposal = this._blank(event.id);
          this.proposals.set(event.id, proposal);
          this.votes.set(event.id, new Map());
        }
        proposal.status = 'finalized';
        proposal.passed = event.passed;
        proposal.forVotes = event.forVotes.toString();
        proposal.againstVotes = event.againstVotes.toString();
        proposal.quorum = event.quorum.toString();
        proposal.finalizedAt = event.blockNumber == null ? null : Number(event.blockNumber);
        break;
      }

      default:
        break;
    }

    return event;
  }

  getProposal(id) {
    const proposal = this.proposals.get(String(id));
    return proposal ? { ...proposal, votes: [...proposal.votes] } : null;
  }

  getStatus(id) {
    const proposal = this.proposals.get(String(id));
    return proposal ? proposal.status : null;
  }

  listProposals() {
    return [...this.proposals.values()].map((p) => this.getProposal(p.id));
  }
}

module.exports = { ProposalStore };
