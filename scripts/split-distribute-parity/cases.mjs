// The split Distribute plan: pure input, no expectations from Actual. Each case is a split
// transaction (the parent's signed amount and its splits' signed amounts, in integer minor units)
// whose splits do not add up to the parent, so Actual shows its Distribute button. The runner
// presses that button in Actual's own TransactionTable and records what it saves. README.md has
// the sources.
export const TIME_ZONE = 'UTC';
export const SEED = 20261201;
export const SEEDED_CASE_COUNT = 200;

// Named cases. `description` says what the case is for, not what Actual does.
export const NAMED_CASES = [
  { id: 'empty-one-of-two', description: 'One entered split and one empty one, a payment.', parent: -10000, children: [-2500, 0] },
  { id: 'empty-two-even', description: 'Two empty splits, a remainder that divides evenly.', parent: -1000, children: [0, 0] },
  { id: 'empty-three-odd-cents-deposit', description: 'Three empty splits on a deposit, a remainder with odd cents.', parent: 1000, children: [0, 0, 0] },
  { id: 'empty-three-odd-cents-payment', description: 'Three empty splits on a payment, a remainder with odd cents (floor of a negative share).', parent: -1000, children: [0, 0, 0] },
  { id: 'empty-between-entered', description: 'Empty splits between entered ones.', parent: -833, children: [-300, 0, 0, -33] },
  { id: 'empty-remainder-opposite-sign', description: 'Entered splits exceed a payment, so the remainder is positive.', parent: -1000, children: [-1500, 0] },
  { id: 'empty-more-splits-than-cents-payment', description: 'A two-cent payment remainder over three empty splits.', parent: -2, children: [0, 0, 0] },
  { id: 'empty-more-splits-than-cents-deposit', description: 'A one-cent deposit remainder over three empty splits.', parent: 1, children: [0, 0, 0] },
  { id: 'empty-deposit-with-entered', description: 'A deposit with one entered split and one empty.', parent: 5000, children: [1000, 0] },
  { id: 'empty-six', description: 'Six empty splits.', parent: -100, children: [0, 0, 0, 0, 0, 0] },
  { id: 'empty-with-cancelling-entered', description: 'Entered splits that cancel out, plus an empty one.', parent: -1000, children: [500, -500, 0] },
  { id: 'proportional-two-even', description: 'No empty split, equal splits, an even remainder.', parent: -1234, children: [-500, -500] },
  { id: 'proportional-unequal', description: 'No empty split, unequal splits on a payment.', parent: -1234, children: [-500, -600] },
  { id: 'proportional-rounding-deposit', description: 'Thirds of a deposit remainder.', parent: 1000, children: [100, 200] },
  { id: 'proportional-rounding-payment', description: 'Thirds of a payment remainder (floor of negative shares).', parent: -1000, children: [-100, -200] },
  { id: 'proportional-shrink', description: 'Splits larger than the payment, so every split shrinks.', parent: -500, children: [-400, -400] },
  { id: 'proportional-mixed-sign', description: 'An outflow and an inflow split.', parent: -1000, children: [-1500, 300] },
  { id: 'proportional-mixed-sign-rounding', description: 'An outflow and an inflow split with a rounding leftover.', parent: -1001, children: [-700, 300] },
  { id: 'proportional-single-split', description: 'One entered split.', parent: -1000, children: [-300] },
  { id: 'proportional-float-below-integer', description: 'A share whose exact value is whole but whose floating-point product lands just below it.', parent: 121, children: [3, 8] },
  { id: 'proportional-float-below-integer-payment', description: 'The same on a payment remainder.', parent: -28, children: [9, 5] },
  { id: 'proportional-seven-one-cent', description: 'Seven one-cent splits, several leftover cents.', parent: -10, children: [-1, -1, -1, -1, -1, -1, -1] },
  { id: 'proportional-large', description: "Amounts near Actual's largest safe amount (MAX_SAFE_NUMBER, 2^51 - 1).", parent: -2000000000000000, children: [-1234567890123456, -687654321098765] },
  { id: 'proportional-one-cent-off', description: 'Splits one cent short.', parent: -10001, children: [-3333, -3333, -3334] },
  { id: 'cancelling-two', description: 'Entered splits that cancel out and no empty split.', parent: 100, children: [500, -500] },
  { id: 'cancelling-three', description: 'Three entered splits that cancel out and no empty split.', parent: -2500, children: [1000, -400, -600] },
];

// Deterministic pseudo-random cases (mulberry32), so the generator and verify.mjs build the same
// list. Splits that cancel out with none empty are left to the named cases above, and every case
// leaves a remainder (Actual shows Distribute only then).
function mulberry32(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function seededCases() {
  const random = mulberry32(SEED);
  const integer = (min, max) => min + Math.floor(random() * (max - min + 1));
  const magnitude = () => {
    const scale = random();
    if (scale < 0.35) return integer(1, 99);
    if (scale < 0.8) return integer(100, 99999);
    return integer(100000, 999999999);
  };
  const cases = [];
  while (cases.length < SEEDED_CASE_COUNT) {
    const parentSign = random() < 0.75 ? -1 : 1;
    const parent = parentSign * magnitude();
    const count = integer(1, 6);
    const emptyChance = random() < 0.5 ? 0 : 0.4;
    const children = Array.from({ length: count }, () => {
      if (random() < emptyChance) return 0;
      const sign = random() < 0.85 ? parentSign : -parentSign;
      // Mostly a share of the parent, as typed splits are; sometimes any size.
      return sign * (random() < 0.7 ? integer(1, Math.abs(parent)) : magnitude());
    });
    const total = children.reduce((sum, amount) => sum + amount, 0);
    if (total === parent) continue;
    if (total === 0 && !children.includes(0)) continue;
    cases.push({ id: `seeded-${String(cases.length).padStart(3, '0')}`, parent, children });
  }
  return cases;
}

export const SEEDED_CASES = seededCases();
export const CASES = [...NAMED_CASES, ...SEEDED_CASES];

for (const item of CASES) {
  if (item.children.reduce((sum, amount) => sum + amount, 0) === item.parent) {
    throw new Error(`${item.id}: the splits add up to the parent, so Actual shows no Distribute button`);
  }
  // Actual's integerToCurrency refuses amounts beyond MAX_SAFE_NUMBER (2^51 - 1).
  if (![item.parent, ...item.children].every(amount => Number.isInteger(amount) && Math.abs(amount) <= 2 ** 51 - 1)) {
    throw new Error(`${item.id}: amounts must be integers within Actual's MAX_SAFE_NUMBER`);
  }
}
