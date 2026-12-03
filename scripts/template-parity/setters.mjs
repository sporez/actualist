// Editor-setter cases for the template editor oracle (imported by generate.mjs).
//
// The pinned reducer (`templateReducer`), the editor pane's dispatch / setPriority / setDescription
// closures and `getDefaultWeeklyStart` run as written: their source is read from the pinned tag and
// evaluated, never re-typed. What the controls under `budget/goals/editor/` send is the one part
// that cannot run without React, so `payloads` below mirrors each control's `updateTemplate(...)`
// call. generate.mjs pins every one of those component sources in the manifest, so a change to a
// control's payload changes a hash and `--check` fails until the table is reviewed.
import { execFileSync } from 'node:child_process';
import { stripTypeScriptTypes } from 'node:module';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

export const editorComponentPaths = [
  'FixedAutomation', 'BySaveAutomation', 'LimitAutomation', 'PercentageAutomation', 'ScheduleAutomation',
  'HistoricalAutomation', 'AmountAdjustment', 'RemainderAutomation', 'LongTermGoalAutomation',
].map(name => `packages/desktop-client/src/components/budget/goals/editor/${name}.tsx`);

const panePath = 'packages/desktop-client/src/components/modals/BudgetAutomationsModal/AutomationEditorPane.tsx';

export async function buildSetters({ oracleRoot, commit, adapters, getInitialState, templateReducer, migrateTemplatesToAutomations, t }) {
  const source = execFileSync('git', ['show', `${commit}:${panePath}`], { cwd: oracleRoot, encoding: 'utf8' });
  const slice = (from, to) => {
    const start = source.indexOf(from);
    const end = source.indexOf(to, start);
    if (start < 0 || end < 0) throw new Error(`Pane source changed: cannot find ${from}`);
    return source.slice(start, end);
  };
  const glue = slice('  const dispatch = (action', '  const disabledTypes');
  const weeklyStart = slice('function getDefaultWeeklyStart', 'type AutomationEditorPaneProps');
  const program = stripTypeScriptTypes(`function buildPane(setEntries, activeIdx, getInitialState, templateReducer) {\n${glue}\nreturn { dispatch, setDescription, setPriority };\n}\n${weeklyStart}`, { mode: 'strip' });
  const { buildPane, getDefaultWeeklyStart } = new Function(...Object.keys(adapters), `${program}\nreturn { buildPane, getDefaultWeeklyStart };`)(...Object.values(adapters));

  // LimitAutomation reads its weekday with date-fns getDay and writes it with setDay, in local time.
  const { setDay } = await import(pathToFileURL(join(oracleRoot, 'node_modules/date-fns/setDay.js')));
  const parseDay = day => { const [y, m, d] = day.split('-').map(Number); return new Date(y, m - 1, d, 12); };
  const localDay = date => `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`;

  // The count fields commit on blur (commitPeriodAmount, commitRepeat, commitPeriods, commitWeight): truncate, at least 1.
  const clampCount = raw => Math.max(1, Math.trunc(Number(raw)) || 1);
  const apply = (template, adjustment, adjustmentType) => ({ type: template.type, adjustment, adjustmentType });
  const limitStart = (template, entries) => template.start ?? getDefaultWeeklyStart(entries);
  // gesture -> the payload the control dispatches (undefined values are cleared fields, as in the app).
  const payloads = {
    'fixed.amount': (_, v) => ({ type: 'periodic', amount: v }),
    'fixed.periodAmount': (tpl, v) => ({ type: 'periodic', period: { period: tpl.period?.period ?? 'month', amount: v } }),
    'fixed.periodUnit': (tpl, v) => ({ type: 'periodic', period: { period: v, amount: tpl.period?.amount ?? 1 } }),
    'fixed.periodAmountText': (tpl, raw) => (clampCount(raw) === (tpl.period?.amount ?? 1) ? null : { type: 'periodic', period: { period: tpl.period?.period ?? 'month', amount: clampCount(raw) } }),
    'fixed.starting': (_, v) => ({ type: 'periodic', starting: v }),
    'by.amount': (tpl, v) => ({ type: tpl.type, amount: v }),
    'by.month': (tpl, v) => ({ type: tpl.type, month: v }),
    'by.repeats': (tpl, v) => (v ? { type: tpl.type, annual: false, repeat: tpl.repeat ?? 1 } : { type: tpl.type, annual: undefined, repeat: undefined }),
    'by.repeatEvery': (tpl, v) => ({ type: tpl.type, repeat: v }),
    'by.repeatEveryText': (tpl, raw) => (clampCount(raw) === (tpl.repeat ?? 1) ? null : { type: tpl.type, repeat: clampCount(raw) }),
    'by.repeatUnit': (tpl, v) => ({ type: tpl.type, annual: v === 'year' }),
    'by.spendDown': (tpl, v) => (v ? { type: 'spend', from: (tpl.type === 'spend' ? tpl.from : '') || tpl.month } : { type: 'by' }),
    'by.spendFrom': (_, v) => ({ type: 'spend', from: v }),
    'limit.amount': (_, v) => ({ type: 'limit', amount: v }),
    'limit.cadence': (tpl, v, entries) => (v === 'weekly' && !tpl.start ? { type: 'limit', period: v, start: limitStart(tpl, entries) } : { type: 'limit', period: v }),
    'limit.hold': (_, v) => ({ type: 'limit', hold: v }),
    'limit.weekday': (tpl, v, entries) => ({ type: 'limit', start: localDay(setDay(parseDay(limitStart(tpl, entries)), v)) }),
    'percentage.category': (_, v) => ({ type: 'percentage', category: v }),
    'percentage.percent': (_, v) => ({ type: 'percentage', percent: v }),
    'percentage.previous': (tpl, v) => ({ type: 'percentage', previous: v, ...(v && tpl.category === 'available funds' ? { category: '' } : {}) }),
    'schedule.pick': (_, v) => ({ type: 'schedule', scheduleId: v.id, name: v.name }),
    'schedule.full': (_, v) => ({ type: 'schedule', full: v }),
    'adjustment.unit': (tpl, v) => (v === 'none' ? apply(tpl, undefined, undefined) : apply(tpl, tpl.adjustment ?? 10, v)),
    'adjustment.direction': (tpl, v) => apply(tpl, v === 'decrease' ? -Math.abs(tpl.adjustment ?? 0) : Math.abs(tpl.adjustment ?? 0), 'percent'),
    'adjustment.amount': (tpl, v) => ((tpl.adjustmentType ?? 'percent') === 'fixed' ? apply(tpl, v, 'fixed') : apply(tpl, (tpl.adjustment ?? 0) >= 0 ? v : -v, 'percent')),
    'historical.mode': (_, v) => ({ type: v }),
    'historical.periods': (tpl, v) => (tpl.type === 'average' ? { type: 'average', numMonths: v } : tpl.type === 'weeklyAverage' ? { type: 'weeklyAverage', numWeeks: v } : { type: 'copy', lookBack: v }),
    'historical.periodsText': (tpl, raw) => {
      const current = tpl.type === 'average' ? tpl.numMonths : tpl.type === 'weeklyAverage' ? tpl.numWeeks : tpl.lookBack;
      if (clampCount(raw) === current) return null;
      return tpl.type === 'average' ? { type: 'average', numMonths: clampCount(raw) } : tpl.type === 'weeklyAverage' ? { type: 'weeklyAverage', numWeeks: clampCount(raw) } : { type: 'copy', lookBack: clampCount(raw) };
    },
    'historical.weekday': (_, v) => ({ type: 'weeklyAverage', weekday: v }),
    'remainder.weightText': (tpl, raw) => (clampCount(raw) === (tpl.weight ?? 1) ? null : { type: 'remainder', weight: clampCount(raw) }),
    'remainder.weight': (_, v) => ({ type: 'remainder', weight: v }),
    'goal.amount': (_, v) => ({ type: 'goal', amount: v }),
  };

  const run = (input, active, steps) => {
    let entries = migrateTemplatesToAutomations(input).map((entry, i) => ({ id: `automation-${i}`, template: entry.template, displayType: getInitialState(entry.template).displayType }));
    const pane = buildPane(update => { entries = update(entries); }, active, getInitialState, templateReducer);
    const dispatched = [];
    for (const [gesture, value] of steps) {
      if (gesture === 'type') {
        dispatched.push({ action: 'set-type', payload: value });
        pane.dispatch({ type: 'set-type', payload: value });
      } else if (gesture === 'priority') {
        // The Priority field floors at 0 and rounds, as AutomationEditorPane's onChangeValue does.
        dispatched.push({ action: 'setPriority', payload: Math.max(0, Math.round(value)) });
        pane.setPriority(Math.max(0, Math.round(value)));
      } else if (gesture === 'priorityText') {
        // The Priority field ignores an empty or non-numeric entry, rounds, and floors at 0.
        const parsed = Math.round(Number(value));
        if (value === '' || Number.isNaN(parsed)) { dispatched.push({ action: 'none' }); continue; }
        dispatched.push({ action: 'setPriority', payload: Math.max(0, parsed) });
        pane.setPriority(Math.max(0, parsed));
      } else if (gesture === 'note') {
        dispatched.push({ action: 'setDescription', payload: value });
        pane.setDescription(value);
      } else {
        const payload = payloads[gesture](entries[active].template, value, entries.map(({ template, displayType }) => ({ template, displayType })));
        if (payload === null) { dispatched.push({ action: 'none' }); continue; }
        dispatched.push({ action: 'update-template', payload: JSON.stringify(payload) });
        pane.dispatch({ type: 'update-template', payload });
      }
    }
    return { dispatched, expected: JSON.stringify(entries.map(entry => entry.template)) };
  };

  const periodic3 = t('periodic', { amount: 400, period: { period: 'week', amount: 3 }, starting: '2026-09-01', priority: 3 });
  const byThrice = t('by', { amount: 1200, month: '2027-09', annual: false, repeat: 3, priority: 2 });
  const periodic = t('periodic', { amount: 400, period: { period: 'month', amount: 1 }, starting: '2026-09-01', priority: 3, description: 'Keep note' });
  const simple = t('simple', { monthly: 400, priority: 1, description: 'Simple note' });
  const by = t('by', { amount: 1200, month: '2027-09', annual: true, repeat: 1, priority: 2, description: 'By note' });
  const byOnce = t('by', { amount: 1200, month: '2027-09', priority: 2 });
  const byMonths = t('by', { amount: 1200, month: '2027-09', annual: false, repeat: 2, priority: 2 });
  const spend = t('spend', { amount: 1200, month: '2027-09', from: '2027-03', annual: false, repeat: 2, priority: 2 });
  const limit = t('limit', { amount: 500, period: 'monthly', hold: false, priority: null });
  const weeklyLimit = t('limit', { amount: 500, period: 'weekly', start: '2026-09-07', hold: true, priority: null });
  const percentage = t('percentage', { percent: 15, category: 'all income', previous: false, priority: 1, description: 'Percent note' });
  const schedule = t('schedule', { scheduleId: 'rent', name: 'Rent', priority: 1, description: 'Schedule note' });
  const average = t('average', { numMonths: 3, priority: 2, description: 'Average note' });
  const copy = t('copy', { lookBack: 5, priority: 3, description: 'Copy note' });
  const remainder = t('remainder', { weight: 2, priority: null, description: 'Remainder note' });
  const goal = t('goal', { amount: 1000, description: 'Goal note' });
  const refill = t('refill', { priority: 2 });
  const withAdjustment = (template, adjustment, adjustmentType) => ({ ...template, adjustment, ...(adjustmentType ? { adjustmentType } : {}) });
  const weekly = t('weeklyAverage', { numWeeks: 12, weekday: 'monday', priority: 2, description: 'Weekly note' });
  const weeklyPercent = withAdjustment(weekly, 15, 'percent');
  const weeklyFixed = withAdjustment(weekly, 10, 'fixed');

  const cases = [
    // [id, templates, steps, active, oracleOnlyReason]
    ['fixed-amount', [periodic], [['fixed.amount', 250.5]]],
    ['fixed-amount-negative', [periodic], [['fixed.amount', -50]]],
    ['fixed-period-amount', [periodic], [['fixed.periodAmount', 3]]],
    ['fixed-period-week-keeps-start', [periodic], [['fixed.periodUnit', 'week']]],
    ['fixed-period-year-keeps-amount', [periodic], [['fixed.periodUnit', 'year']]],
    ['fixed-period-day-then-amount', [periodic], [['fixed.periodUnit', 'day'], ['fixed.periodAmount', 10]]],
    ['fixed-starting', [periodic], [['fixed.starting', '2026-11-15']]],
    ['fixed-priority', [periodic], [['priority', 5]]],
    ['fixed-priority-zero', [periodic], [['priority', 0]]],
    ['fixed-note-set', [periodic], [['note', 'Rent\nsecond line']]],
    ['fixed-note-cleared', [periodic], [['note', '   ']]],
    ['fixed-every-field', [periodic], [['fixed.amount', 75], ['fixed.periodUnit', 'week'], ['fixed.periodAmount', 2], ['fixed.starting', '2026-10-05'], ['priority', 6], ['note', 'Biweekly']]],
    ['simple-amount-converts', [simple], [['fixed.amount', 450]]],
    ['simple-note-survives-priority', [simple], [['priority', 4]]],
    ['by-amount', [by], [['by.amount', 900]]],
    ['by-month', [by], [['by.month', '2028-01']]],
    ['by-repeats-off', [by], [['by.repeats', false]]],
    ['by-repeats-on-from-once', [byOnce], [['by.repeats', true]]],
    ['by-repeat-every', [by], [['by.repeatEvery', 4]]],
    ['by-repeat-unit-year', [byMonths], [['by.repeatUnit', 'year']]],
    ['by-repeat-unit-month', [by], [['by.repeatUnit', 'month']]],
    ['by-spend-down-on', [by], [['by.spendDown', true]]],
    ['by-spend-down-on-then-month', [by], [['by.spendDown', true], ['by.month', '2028-01']]],
    ['by-spend-down-off', [spend], [['by.spendDown', false]]],
    ['by-spend-down-off-then-on', [spend], [['by.spendDown', false], ['by.spendDown', true]]],
    ['by-spend-from', [spend], [['by.spendFrom', '2027-05']]],
    ['spend-repeats-off-stays-spend', [spend], [['by.repeats', false]]],
    ['spend-amount-keeps-from', [spend], [['by.amount', 600]]],
    ['limit-amount', [limit], [['limit.amount', 750]]],
    ['limit-hold-on', [limit], [['limit.hold', true]]],
    ['limit-hold-off', [weeklyLimit], [['limit.hold', false]]],
    ['limit-cadence-weekly-defaults-start', [limit], [['limit.cadence', 'weekly']]],
    ['limit-cadence-weekly-start-from-other-automations', [periodic, t('by', { amount: 100, month: '2026-08', priority: 1 }), limit], [['limit.cadence', 'weekly']], 2],
    ['limit-cadence-weekly-keeps-start', [t('limit', { amount: 500, period: 'daily', start: '2026-09-09', hold: false, priority: null })], [['limit.cadence', 'weekly']]],
    ['limit-cadence-daily', [limit], [['limit.cadence', 'daily']]],
    ['limit-cadence-monthly-keeps-start', [weeklyLimit], [['limit.cadence', 'monthly']]],
    ['limit-weekday-wednesday', [weeklyLimit], [['limit.weekday', 3]]],
    ['limit-weekday-sunday', [weeklyLimit], [['limit.weekday', 0]]],
    ['limit-weekday-saturday', [weeklyLimit], [['limit.weekday', 6]]],
    ['limit-weekday-after-switching-to-weekly', [limit], [['limit.cadence', 'weekly'], ['limit.weekday', 5]]],
    ['limit-priority-ignored', [limit], [['priority', 4]]],
    ['percentage-source-income', [percentage], [['percentage.category', 'income-1']]],
    ['percentage-source-all-income', [t('percentage', { percent: 15, category: 'income-1', previous: false, priority: 1 })], [['percentage.category', 'all income']]],
    ['percentage-source-available-funds', [percentage], [['percentage.category', 'available funds']]],
    ['percentage-percent', [percentage], [['percentage.percent', 25]]],
    ['percentage-percent-fraction', [percentage], [['percentage.percent', 12.5]]],
    ['percentage-last-month-clears-available-funds', [t('percentage', { percent: 15, category: 'available funds', previous: false, priority: 1 })], [['percentage.previous', true]]],
    ['percentage-last-month-keeps-source', [t('percentage', { percent: 15, category: 'income-1', previous: false, priority: 1 })], [['percentage.previous', true]]],
    ['percentage-this-month', [t('percentage', { percent: 15, category: 'income-1', previous: true, priority: 1 })], [['percentage.previous', false]]],
    ['percentage-priority', [percentage], [['priority', 7]]],
    ['schedule-pick', [schedule], [['schedule.pick', { id: 'utilities', name: 'Utilities' }]]],
    ['schedule-full-on', [schedule], [['schedule.full', true]]],
    ['schedule-full-off', [t('schedule', { scheduleId: 'rent', name: 'Rent', full: true, priority: 1 })], [['schedule.full', false]]],
    ['schedule-priority', [schedule], [['priority', 3]]],
    ['schedule-adjustment-percent-on', [schedule], [['adjustment.unit', 'percent']]],
    ['schedule-adjustment-fixed-on', [schedule], [['adjustment.unit', 'fixed']]],
    ['schedule-adjustment-off', [withAdjustment(schedule, -25, 'percent')], [['adjustment.unit', 'none']]],
    ['schedule-adjustment-percent-to-fixed', [withAdjustment(schedule, -25, 'percent')], [['adjustment.unit', 'fixed']]],
    ['schedule-adjustment-fixed-to-percent', [withAdjustment(schedule, 40, 'fixed')], [['adjustment.unit', 'percent']]],
    ['schedule-adjustment-decrease', [withAdjustment(schedule, 15, 'percent')], [['adjustment.direction', 'decrease']]],
    ['schedule-adjustment-increase', [withAdjustment(schedule, -15, 'percent')], [['adjustment.direction', 'increase']]],
    ['schedule-adjustment-percent-keeps-sign', [withAdjustment(schedule, -15, 'percent')], [['adjustment.amount', 20]]],
    ['schedule-adjustment-fixed-signed', [withAdjustment(schedule, 10, 'fixed')], [['adjustment.amount', -30]]],
    ['schedule-adjustment-on-then-amount', [schedule], [['adjustment.unit', 'percent'], ['adjustment.direction', 'decrease'], ['adjustment.amount', 30]]],
    ['average-months', [average], [['historical.periods', 6]]],
    ['average-adjustment-percent-on', [average], [['adjustment.unit', 'percent']]],
    ['average-adjustment-off', [withAdjustment(average, 15, 'fixed')], [['adjustment.unit', 'none']]],
    ['average-adjustment-percent-to-fixed', [withAdjustment(average, 20, 'percent')], [['adjustment.unit', 'fixed']]],
    ['average-adjustment-untyped-amount', [withAdjustment(average, 20)], [['adjustment.amount', 35]]],
    ['average-priority', [average], [['priority', 9]]],
    ['copy-lookback', [copy], [['historical.periods', 2]]],
    ['copy-priority', [copy], [['priority', 1]]],
    ['copy-limit-survives-lookback', [t('copy', { lookBack: 5, priority: 3, limit: { amount: 100, hold: false, period: 'monthly' } })], [['historical.periods', 2]]],
    ['mode-copy-to-average', [copy], [['historical.mode', 'average']]],
    ['mode-average-to-copy', [average], [['historical.mode', 'copy']]],
    ['mode-average-percent-to-copy-drops-adjustment', [withAdjustment(average, 15, 'percent')], [['historical.mode', 'copy']]],
    ['mode-copy-with-limit-to-average-drops-limit', [t('copy', { lookBack: 5, priority: 3, limit: { amount: 100, hold: false, period: 'monthly' }, description: 'Copy note' })], [['historical.mode', 'average']]],
    ['mode-copy-average-copy-roundtrip', [copy], [['historical.mode', 'average'], ['historical.periods', 8], ['historical.mode', 'copy']]],
    ['mode-priority-survives', [t('average', { numMonths: 4, priority: 7 })], [['historical.mode', 'copy'], ['historical.mode', 'average']]],
    ['mode-average-percent-to-weekly-keeps-percent', [withAdjustment(average, 15, 'percent')], [['historical.mode', 'weeklyAverage']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['mode-average-fixed-to-weekly-drops-fixed', [withAdjustment(average, 15, 'fixed')], [['historical.mode', 'weeklyAverage']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['mode-copy-to-weekly', [copy], [['historical.mode', 'weeklyAverage']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['mode-weekly-percent-to-average-keeps-percent', [weeklyPercent], [['historical.mode', 'average']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['mode-weekly-fixed-to-average-drops-fixed', [weeklyFixed], [['historical.mode', 'average']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['mode-weekly-to-copy', [weeklyPercent], [['historical.mode', 'copy']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['weekly-weeks', [weekly], [['historical.periods', 8]], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['weekly-weekday', [weekly], [['historical.weekday', 'friday']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['weekly-adjustment-percent-on', [weekly], [['adjustment.unit', 'percent']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['weekly-adjustment-percent-to-fixed', [weeklyPercent], [['adjustment.unit', 'fixed']], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['weekly-priority', [weekly], [['priority', 5]], 0, 'weeklyAverage is new in Actual 26.12 and Actualist has no weekly average template'],
    ['fixed-period-amount-text-zero', [periodic3], [['fixed.periodAmountText', '0']]],
    ['fixed-period-amount-text-decimal', [periodic3], [['fixed.periodAmountText', '2.7']]],
    ['fixed-period-amount-text-empty', [periodic3], [['fixed.periodAmountText', '']]],
    ['fixed-period-amount-text-negative', [periodic3], [['fixed.periodAmountText', '-4']]],
    ['by-repeat-every-text-zero', [byThrice], [['by.repeatEveryText', '0']]],
    ['by-repeat-every-text-decimal', [byThrice], [['by.repeatEveryText', '2.5']]],
    ['copy-periods-text-zero', [copy], [['historical.periodsText', '0']]],
    ['copy-periods-text-decimal', [copy], [['historical.periodsText', '2.5']]],
    ['average-periods-text-zero', [average], [['historical.periodsText', '0']]],
    ['average-periods-text-decimal', [average], [['historical.periodsText', '6.9']]],
    ['remainder-weight-text-zero', [t('remainder', { weight: 5, priority: null })], [['remainder.weightText', '0']]],
    ['remainder-weight-text-fraction', [t('remainder', { weight: 5, priority: null })], [['remainder.weightText', '0.5']]],
    ['remainder-weight-text-decimal', [t('remainder', { weight: 5, priority: null })], [['remainder.weightText', '2.5']]],
    ['priority-text-decimal', [periodic], [['priorityText', '4.6']]],
    ['priority-text-negative', [periodic], [['priorityText', '-3']]],
    ['priority-text-large', [periodic], [['priorityText', '1500']]],
    ['priority-text-empty', [periodic], [['priorityText', '']]],
    ['remainder-weight', [remainder], [['remainder.weight', 5]]],
    ['remainder-priority-ignored', [remainder], [['priority', 4]]],
    ['goal-amount', [goal], [['goal.amount', 2500]]],
    ['goal-priority-ignored', [goal], [['priority', 4]]],
    ['goal-note-cleared', [goal], [['note', '']]],
    ['refill-priority', [refill], [['priority', 3]]],
    ['type-fixed-then-amount', [remainder], [['type', 'fixed'], ['fixed.amount', 250]]],
    ['type-by-then-repeats-off', [remainder], [['type', 'by'], ['by.repeats', false]]],
    ['type-percentage-then-last-month', [remainder], [['type', 'percentage'], ['percentage.previous', true]]],
    ['type-schedule-then-adjustment', [remainder], [['type', 'schedule'], ['schedule.pick', { id: 'rent', name: 'Rent' }], ['adjustment.unit', 'fixed']]],
    ['type-historical-then-months', [remainder], [['type', 'historical'], ['historical.periods', 6]]],
    ['type-limit-then-weekly', [remainder], [['type', 'limit'], ['limit.cadence', 'weekly']]],
    ['type-goal-then-amount', [remainder], [['type', 'goal'], ['goal.amount', 3000]]],
    ['type-remainder-then-weight', [periodic], [['type', 'remainder'], ['remainder.weight', 4]]],
  ];
  return cases.map(([id, templates, steps, active = 0, oracleOnly]) => {
    const { dispatched, expected } = run(templates, active, steps);
    return {
      id,
      sourceSymbol: 'AutomationEditorPane.dispatch/setPriority/setDescription; templateReducer; editor/* updateTemplate payloads',
      input: JSON.stringify(templates),
      active,
      steps: steps.map(([gesture, value], index) => ({ gesture, value: JSON.stringify(value), dispatched: dispatched[index] })),
      expected,
      scope: oracleOnly ? 'oracle-only' : 'replay',
      ...(oracleOnly ? { reason: oracleOnly } : {}),
    };
  });
}

