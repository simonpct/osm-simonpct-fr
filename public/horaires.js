// Lecture des formes courantes de opening_hours (« Mo-Fr 09:00-12:00,14:00-18:00; Sa 10:00-17:00 »).
// Toute écriture non reconnue renvoie null : la fiche affiche alors la valeur brute.
const JOURS = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
const minutes = texte => { const [h, m] = texte.split(':').map(Number); return 60 * h + m; };

// Sept listes de plages [début, fin] en minutes, du lundi au dimanche.
export function semaine(valeur) {
  if (!valeur) return null;
  if (valeur.trim() === '24/7') return JOURS.map(() => [[0, 1440]]);
  const resultat = JOURS.map(() => []);
  for (const regle of valeur.split(';').map(r => r.trim()).filter(Boolean)) {
    const m = /^(?:((?:Mo|Tu|We|Th|Fr|Sa|Su|PH)(?:\s*[-,]\s*(?:Mo|Tu|We|Th|Fr|Sa|Su|PH))*)\s+)?(off|closed|\d\d:\d\d\s*-\s*\d\d:\d\d(?:\s*,\s*\d\d:\d\d\s*-\s*\d\d:\d\d)*)$/.exec(regle);
    if (!m) return null;
    const jours = new Set();
    for (const morceau of (m[1] ?? 'Mo-Su').split(',').map(x => x.trim())) {
      if (morceau === 'PH') continue; // jours fériés non pris en compte
      const [a, b = a] = morceau.split('-').map(x => JOURS.indexOf(x.trim()));
      if (a < 0 || b < 0) return null;
      for (let j = a; ; j = (j + 1) % 7) { jours.add(j); if (j === b) break; }
    }
    const plages = /^(off|closed)$/.test(m[2]) ? [] : m[2].split(',').map(p => {
      const [debut, fin] = p.split('-').map(x => minutes(x.trim()));
      return [debut, fin > debut ? fin : fin + 1440]; // après minuit
    });
    for (const j of jours) resultat[j] = plages;
  }
  return resultat;
}

export const heure = m => `${String(Math.floor(m / 60) % 24).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;

// Jour (0 = lundi) et minute à Nancy.
export function maintenant(date = new Date()) {
  const parties = Object.fromEntries(new Intl.DateTimeFormat('en-GB', {timeZone: 'Europe/Paris',
    weekday: 'short', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'}).formatToParts(date).map(p => [p.type, p.value]));
  return {jour: ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].indexOf(parties.weekday),
    minute: 60 * Number(parties.hour) + Number(parties.minute)};
}

export function etat(plages, {jour, minute} = maintenant()) {
  const veille = plages[(jour + 6) % 7].find(([, fin]) => fin > minute + 1440);
  const enCours = veille ? [0, veille[1] - 1440] : plages[jour].find(([d, f]) => d <= minute && minute < f);
  if (enCours) return {ouvert: true, texte: `ferme à ${heure(enCours[1])}`};
  const suite = plages[jour].find(([d]) => d > minute);
  return {ouvert: false, texte: suite ? `ouvre à ${heure(suite[0])}` : ''};
}
