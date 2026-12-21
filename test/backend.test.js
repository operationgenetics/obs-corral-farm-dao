'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { AbiCoder, Interface, getAddress, id: keccak256, zeroPadValue } = require('ethers');

const { EVENT_SIGNATURES, decodeCorralLog } = require('../backend/events');
const { CORRAL_ABI } = require('../backend/abi');
const { ProposalStore } = require('../backend');

const coder = AbiCoder.defaultAbiCoder();
const DAO = '0x1111111111111111111111111111111111111111';
const ALICE = getAddress(`0x${'a11ce'.padStart(40, '0')}`);
const BOB = getAddress(`0x${'b0b'.padStart(40, '0')}`);
const OTHER = '0x2222222222222222222222222222222222222222';

let logSeq = 0;
function base(extra = {}) {
  return {
    address: DAO,
    transactionHash: `0x${String(++logSeq).padStart(64, '0')}`,
    logIndex: logSeq,
    blockNumber: 100 + logSeq,
    ...extra,
  };
}

function createdLog({ id = 42n, proposer = ALICE, category = 2, budget = 1000n, deadline = 777n } = {}) {
  return base({
    topics: [
      keccak256(EVENT_SIGNATURES.ProposalCreated),
      coder.encode(['uint256'], [id]),
      zeroPadValue(proposer, 32),
    ],
    // First data word is deliberately NOT the proposal id: a decoder that trusts
    // an ABI claiming all inputs are non-indexed would read the id from here.
    data: coder.encode(['uint8', 'uint256', 'uint256'], [category, budget, deadline]),
  });
}

function votedLog({ id = 42n, voter = BOB, support = true, weight = 60n } = {}) {
  return base({
    topics: [
      keccak256(EVENT_SIGNATURES.Voted),
      coder.encode(['uint256'], [id]),
      zeroPadValue(voter, 32),
    ],
    data: coder.encode(['bool', 'uint256'], [support, weight]),
  });
}

function finalizedLog({ id = 42n, passed = true, forVotes = 160n, againstVotes = 40n, quorum = 100n } = {}) {
  return base({
    topics: [keccak256(EVENT_SIGNATURES.ProposalFinalized), coder.encode(['uint256'], [id])],
    data: coder.encode(['bool', 'uint256', 'uint256', 'uint256'], [passed, forVotes, againstVotes, quorum]),
  });
}

test('ProposalCreated: id comes from topic1, not from data', () => {
  const log = createdLog({ id: 42n, deadline: 777n });
  const decoded = decodeCorralLog(log);

  assert.equal(decoded.name, 'ProposalCreated');
  assert.equal(decoded.id, '42');
  assert.equal(decoded.proposer.toLowerCase(), ALICE.toLowerCase());
  assert.equal(decoded.category, 2n);
  assert.equal(decoded.budgetOBS, 1000n);
  assert.equal(decoded.deadline, 777n, 'data is decoded in its real slots');

  // Prove the hazard this decoder avoids: a stale ABI with every input
  // non-indexed cannot even parse a LOG3 record.
  const staleAbi = [{
    type: 'event',
    name: 'ProposalCreated',
    anonymous: false,
    inputs: ['uint256', 'address', 'uint8', 'uint256', 'uint256'].map((type, i) => ({
      name: ['id', 'proposer', 'category', 'budgetOBS', 'deadline'][i],
      type,
      indexed: false,
    })),
  }];
  assert.throws(() => new Interface(staleAbi).parseLog(log));
});

test('Voted: id/voter from topics, support/weight from data', () => {
  const decoded = decodeCorralLog(votedLog({ id: 7n, voter: BOB, support: false, weight: 25n }));
  assert.equal(decoded.name, 'Voted');
  assert.equal(decoded.id, '7');
  assert.equal(decoded.voter.toLowerCase(), BOB.toLowerCase());
  assert.equal(decoded.support, false);
  assert.equal(decoded.weight, 25n);
});

test('ProposalFinalized: LOG2 with id in topic1', () => {
  const decoded = decodeCorralLog(finalizedLog({ id: 9n }));
  assert.equal(decoded.name, 'ProposalFinalized');
  assert.equal(decoded.id, '9');
  assert.equal(decoded.passed, true);
  assert.equal(decoded.forVotes, 160n);
  assert.equal(decoded.againstVotes, 40n);
  assert.equal(decoded.quorum, 100n);
});

test('foreign addresses and unknown topics are ignored', () => {
  assert.equal(decodeCorralLog(createdLog(), { address: OTHER }), null);
  assert.equal(decodeCorralLog({ ...createdLog(), topics: [keccak256('Nope(uint256)')] }), null);
});

test('wrong topic count is rejected instead of silently mis-mapped', () => {
  const log = createdLog();
  assert.throws(() => decodeCorralLog({ ...log, topics: log.topics.slice(0, 2) }), /3 topics/);
});

test('store reflects create -> votes -> finalize, including API status', () => {
  const store = new ProposalStore();
  store.applyLog(createdLog({ id: 42n, budget: 1000n }));
  assert.equal(store.getStatus('42'), 'open');
  assert.equal(store.getProposal('42').votes.length, 0);

  store.applyLog(votedLog({ id: 42n, voter: ALICE, support: true, weight: 100n }));
  store.applyLog(votedLog({ id: 42n, voter: BOB, support: false, weight: 40n }));
  const open = store.getProposal('42');
  assert.equal(open.forVotes, '100');
  assert.equal(open.againstVotes, '40');
  assert.equal(open.status, 'open');

  store.applyLog(finalizedLog({ id: 42n, passed: true, forVotes: 100n, againstVotes: 40n, quorum: 90n }));
  const finalized = store.getProposal('42');
  assert.equal(finalized.status, 'finalized', 'finalize updates API status');
  assert.equal(finalized.passed, true);
  assert.equal(finalized.quorum, '90');
  assert.equal(finalized.forVotes, '100');
  assert.equal(finalized.againstVotes, '40');
  assert.notEqual(finalized.finalizedAt, null, 'finalizedAt recorded');
  assert.equal(store.listProposals().length, 1);
});

test('replayed logs are idempotent', () => {
  const store = new ProposalStore();
  const create = createdLog({ id: 5n });
  const vote = votedLog({ id: 5n, weight: 10n });
  const finalize = finalizedLog({ id: 5n, forVotes: 10n, againstVotes: 0n, quorum: 1n });

  for (const log of [create, vote, finalize]) store.applyLog(log);
  const before = store.getProposal('5');
  for (const log of [create, vote, finalize]) assert.equal(store.applyLog(log), null);
  const after = store.getProposal('5');

  assert.deepEqual(after, before);
  assert.equal(after.votes.length, 1);
  assert.equal(after.forVotes, '10');
});

test('ABI: joinDAO non-payable and events carry the bytecode topic layout', () => {
  const abi = CORRAL_ABI;
  const join = abi.find((f) => f.type === 'function' && f.name === 'joinDAO');
  assert.equal(join.stateMutability, 'nonpayable');

  const indexedCounts = {};
  for (const fragment of abi) {
    if (fragment.type === 'event') {
      indexedCounts[fragment.name] = fragment.inputs.filter((i) => i.indexed).length;
    }
  }
  assert.deepEqual(indexedCounts, {
    ProposalCreated: 2,
    Voted: 2,
    ProposalFinalized: 1,
  });

  // The compiled artifact must not disagree with the handed-down ABI.
  const artifact = path.join(__dirname, '..', 'out', 'ObsCorralFarmDAO.sol', 'ObsCorralFarmDAO.json');
  if (fs.existsSync(artifact)) {
    const compiled = JSON.parse(fs.readFileSync(artifact, 'utf8')).abi;
    assert.equal(compiled.find((f) => f.name === 'joinDAO').stateMutability, 'nonpayable');
    for (const [name, count] of Object.entries(indexedCounts)) {
      assert.equal(compiled.find((f) => f.type === 'event' && f.name === name).inputs.filter((i) => i.indexed).length, count);
    }
  }
});
