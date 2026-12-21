'use strict';

/**
 * Canonical ABI fragments for the DAO surface consumed off-chain.
 *
 * The event `indexed` flags here are DERIVED from the same topic layouts the
 * decoder uses, so the ABI cannot drift away from the emitted bytecode. Note
 * that decoding never consults these flags — see `events.js`.
 */

const { LAYOUTS } = require('./events');

const CORRAL_ABI = Object.freeze([
  // Explicitly non-payable: membership is paid in LP, not ETH. Send value: 0.
  Object.freeze({
    type: 'function',
    name: 'joinDAO',
    inputs: [],
    outputs: [],
    stateMutability: 'nonpayable',
  }),
  ...Object.values(LAYOUTS).map((layout) =>
    Object.freeze({
      type: 'event',
      name: layout.name,
      anonymous: false,
      inputs: [
        ...layout.topics.map((f) => Object.freeze({ name: f.name, type: f.type, indexed: true })),
        ...layout.data.map((f) => Object.freeze({ name: f.name, type: f.type, indexed: false })),
      ],
    })
  ),
]);

module.exports = { CORRAL_ABI };
