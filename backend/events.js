'use strict';

/**
 * Corral event decoding, driven by TOPIC LAYOUT rather than an ABI's `indexed` flags.
 *
 * A stale/hand-written ABI can claim every input is non-indexed even though the
 * bytecode emits LOG3 (topic0 + 2 indexed topics). Using `Interface.parseLog()`
 * with such an ABI mis-maps the data — including the proposal id. Here each event
 * is keyed by its topic0 hash and decoded from the exact topic/data slots the EVM
 * actually emits.
 */

const { AbiCoder, id: keccak256, getAddress } = require('ethers');

const coder = AbiCoder.defaultAbiCoder();

/** Canonical event signatures (argument types come from the compiled contract). */
const EVENT_SIGNATURES = Object.freeze({
  ProposalCreated: 'ProposalCreated(uint256,address,uint8,uint256,uint256)',
  Voted: 'Voted(uint256,address,bool,uint256)',
  ProposalFinalized: 'ProposalFinalized(uint256,bool,uint256,uint256,uint256)',
});

/**
 * Explicit layouts keyed by topic0. `topicCount` includes topic0 itself.
 * `topics` are the indexed arguments in slot order (topic1, topic2, ...).
 * `data` is the ABI-encoded tail of non-indexed arguments.
 */
const LAYOUTS = Object.freeze({
  [keccak256(EVENT_SIGNATURES.ProposalCreated)]: Object.freeze({
    name: 'ProposalCreated',
    topicCount: 3, // LOG3
    topics: [
      { name: 'id', type: 'uint256' },
      { name: 'proposer', type: 'address' },
    ],
    data: [
      { name: 'category', type: 'uint8' },
      { name: 'budgetOBS', type: 'uint256' },
      { name: 'deadline', type: 'uint256' },
    ],
  }),
  [keccak256(EVENT_SIGNATURES.Voted)]: Object.freeze({
    name: 'Voted',
    topicCount: 3, // LOG3
    topics: [
      { name: 'id', type: 'uint256' },
      { name: 'voter', type: 'address' },
    ],
    data: [
      { name: 'support', type: 'bool' },
      { name: 'weight', type: 'uint256' },
    ],
  }),
  [keccak256(EVENT_SIGNATURES.ProposalFinalized)]: Object.freeze({
    name: 'ProposalFinalized',
    topicCount: 2, // LOG2
    topics: [{ name: 'id', type: 'uint256' }],
    data: [
      { name: 'passed', type: 'bool' },
      { name: 'forVotes', type: 'uint256' },
      { name: 'againstVotes', type: 'uint256' },
      { name: 'quorum', type: 'uint256' },
    ],
  }),
});

function decodeTopicValue(topic, type) {
  if (type === 'address') return getAddress(`0x${String(topic).slice(-40)}`);
  const [value] = coder.decode([type], topic);
  return value;
}

/**
 * Decode one log. Returns `null` for a log from another address/contract or an
 * unrelated topic0, so callers can feed an entire receipt without pre-filtering.
 *
 * @param {object} log ethers/viem-style log with `topics` and `data`.
 * @param {object} [options] `options.address` restricts to the DAO address.
 */
function decodeCorralLog(log, options = {}) {
  if (!log || !Array.isArray(log.topics) || log.topics.length === 0) return null;

  if (options.address) {
    if (!log.address || getAddress(log.address) !== getAddress(options.address)) return null;
  }

  const layout = LAYOUTS[String(log.topics[0]).toLowerCase()];
  if (!layout) return null;

  if (log.topics.length !== layout.topicCount) {
    throw new Error(
      `${layout.name}: expected ${layout.topicCount} topics (topic layout), got ${log.topics.length}`
    );
  }

  const decoded = {
    name: layout.name,
    address: log.address ? getAddress(log.address) : undefined,
    transactionHash: log.transactionHash,
    logIndex: log.logIndex,
    blockNumber: log.blockNumber,
  };

  layout.topics.forEach((field, i) => {
    decoded[field.name] = decodeTopicValue(log.topics[i + 1], field.type);
  });

  const data = typeof log.data === 'string' && log.data.startsWith('0x') ? log.data : '0x';
  const values = coder.decode(layout.data.map((f) => f.type), data);
  layout.data.forEach((field, i) => {
    decoded[field.name] = values[i];
  });

  // String ids are stable API keys regardless of bigint/hex representation upstream.
  if (decoded.id !== undefined) decoded.id = decoded.id.toString();
  return decoded;
}

module.exports = { EVENT_SIGNATURES, LAYOUTS, decodeCorralLog };
