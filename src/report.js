const dayFormats = new Map();
const displayFormats = new Map();

export const browserZone = new Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC';
const statusByEvent = { assign:'Assigned', repair:'In repair', retire:'Retired', loss:'Lost', 'follow-up':'Lost', replace:'Replaced' };

export const lastOperationalEvent = (asset) => asset.history.findLast(event => event.kind !== 'transfer');
export const siteOf = (asset) => asset.history.findLast(event => ['register','transfer'].includes(event.kind)).site;
export const statusOf = (asset) => statusByEvent[lastOperationalEvent(asset).kind] || 'Available';

export function timeZone(value) {
  if (typeof value !== 'string' || !value.trim() || value.length > 80 || /^[+-]/.test(value.trim())) return '';
  try { return new Intl.DateTimeFormat('en', {timeZone:value.trim()}).resolvedOptions().timeZone; }
  catch { return ''; }
}

export function dayInZone(now, zone) {
  if (!dayFormats.has(zone)) dayFormats.set(zone, new Intl.DateTimeFormat('en', {
    timeZone:zone, calendar:'iso8601', numberingSystem:'latn', year:'numeric', month:'2-digit', day:'2-digit',
  }));
  const parts = Object.fromEntries(dayFormats.get(zone).formatToParts(now).map(({type,value}) => [type,value]));
  return `${parts.year}-${parts.month}-${parts.day}`;
}

export function eventDate(event) {
  const zone = event.site?.zone || browserZone;
  if (!displayFormats.has(zone)) displayFormats.set(zone, new Intl.DateTimeFormat(undefined, {
    timeZone:zone, dateStyle:'medium', timeStyle:'short',
  }));
  return displayFormats.get(zone).format(new Date(event.at)) + ' · ' + zone;
}

export function equipmentRow(asset, now) {
  const last = lastOperationalEvent(asset);
  const site = siteOf(asset);
  const zone = last.kind === 'assign' ? last.site?.zone || browserZone : site?.zone || browserZone;
  const state = statusOf(asset);
  const loss = state === 'Lost' ? asset.history.findLast(event => event.kind === 'loss') : null;
  const today = dayInZone(now, zone);
  const late = last.kind === 'assign' && !!last.due && last.due < today;
  return { asset, site, zone, state, late, today, condition:asset.history.at(-1).condition,
    holder:last.kind === 'assign' ? last.person : '', due:last.kind === 'assign' ? last.due : '',
    lastHolder:loss?.person || '', followUp:loss ? last.followUp || loss.person || '' : '',
    replacementId:last.replacementId || '' };
}

function csvCell(value) {
  const text = String(value ?? '');
  const escaped = /^[\t\r\n ]*[=+@-]/.test(text) ? "'" + text : text;
  return /[",\r\n]/.test(escaped) ? '"' + escaped.replaceAll('"','""') + '"' : escaped;
}

export function equipmentCsv(rows) {
  const header = ['Equipment','Serial','Current site','Location detail','Calendar time zone','Calendar day','Status','Holder','Return due','Overdue',
    'Condition','Last holder','Follow-up assigned to','Replacement equipment ID'];
  return '\ufeff' + [header, ...rows.map(row => [
    row.asset.name, row.asset.serial, row.site?.name, row.asset.location, row.zone,
    row.today, row.state, row.holder, row.due, row.late ? 'Yes' : 'No', row.condition, row.lastHolder, row.followUp, row.replacementId,
  ])].map(row => row.map(csvCell).join(',')).join('\r\n') + '\r\n';
}
