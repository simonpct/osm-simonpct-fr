// Fiches au clic : bulle détaillée sur ordinateur, panneau en bas sur téléphone.
// Les textes viennent d'OSM : toujours posés avec textContent, jamais interprétés comme du HTML.
import {semaine, etat, heure, maintenant} from './horaires.js';

const JOURS = ['Lundi', 'Mardi', 'Mercredi', 'Jeudi', 'Vendredi', 'Samedi', 'Dimanche'];
const TYPES_OSM = {N: 'node', W: 'way', R: 'relation'};
const telephone = () => matchMedia('(max-width: 600px), (max-height: 500px)').matches;

let fermer = () => {};

function el(balise, classe, texte) {
  const e = document.createElement(balise);
  if (classe) e.className = classe;
  if (texte != null) e.textContent = texte;
  return e;
}

function lien(texte, url) {
  const a = el('a', null, texte);
  a.href = url;
  a.target = '_blank';
  a.rel = 'noopener';
  return a;
}

function bouton(texte, action) {
  const b = el('button', null, texte);
  b.type = 'button';
  b.addEventListener('click', action);
  return b;
}

function tableHoraires(valeur) {
  const bloc = el('div', 'horaires'), jours = semaine(valeur);
  if (!jours) { bloc.append(el('p', 'brut', valeur)); return bloc; }
  const aujourdhui = maintenant().jour;
  jours.forEach((plages, j) => {
    const ligne = bloc.appendChild(el('div', j === aujourdhui ? 'jour actuel' : 'jour'));
    ligne.append(el('span', null, JOURS[j]),
      el('span', null, plages.map(([d, f]) => `${heure(d)} – ${heure(f)}`).join(', ') || 'Fermé'));
  });
  return bloc;
}

function pastille([ref, couleur, texte], couleurTexte, action) {
  const b = action ? bouton(ref, action) : el('span', null, ref);
  b.className = 'pastille';
  b.style.background = couleur;
  b.style.color = texte || couleurTexte(couleur);
  return b;
}

// Contenu d'une fiche : {titre, sousTitre, icone, corps, actions}
function contenu({calque, p, lieu, categories, couleurTexte, choisirLigne}, surTelephone) {
  const corps = el('div', 'corps'), actions = el('div', 'actions');
  const [lon, lat] = lieu;
  const itineraire = lien('Itinéraire', `https://www.openstreetmap.org/directions?to=${lat}%2C${lon}`);

  if (calque === 'lignes') {
    choisirLigne(p.ref);
    return {titre: 'Ligne ' + p.ref, sousTitre: 'Tracé mis en avant', corps, actions};
  }

  if (calque === 'arrets' || calque === 'quais') {
    const lignes = JSON.parse(p.lignes);
    const liste = el('div', 'liste');
    for (const l of lignes) {
      const rang = liste.appendChild(el('div', 'ligne'));
      rang.append(pastille(l, couleurTexte), bouton('Afficher le tracé ›', () => choisirLigne(l[0])));
    }
    if (surTelephone && lignes.length) {
      const rangee = corps.appendChild(el('div', 'pastilles'));
      rangee.append(...lignes.map(l => pastille(l, couleurTexte, () => choisirLigne(l[0]))));
      liste.hidden = true;
      actions.append(bouton('Voir les lignes', () => { liste.hidden = !liste.hidden; }));
    }
    corps.append(liste);
    actions.append(itineraire);
    const nombre = lignes.length ? `${lignes.length} ligne${lignes.length > 1 ? 's' : ''}` : 'Arrêt';
    return {titre: p.name || 'Arrêt', sousTitre: nombre, corps, actions};
  }

  const type = categories[p.category];
  const jours = semaine(p.opening_hours);
  const ouverture = jours && etat(jours);
  const sousTitre = [p.name && type,
    ouverture && [ouverture.ouvert ? 'Ouvert' : 'Fermé', ouverture.texte].filter(Boolean).join(', ')].filter(Boolean).join(' · ');
  const horaires = p.opening_hours ? tableHoraires(p.opening_hours) : null;
  if (horaires) corps.append(horaires);
  if (p.wheelchair === 'yes') corps.append(el('span', 'puce', '♿ Accessible'));
  if (p.wheelchair === 'limited') corps.append(el('span', 'puce', '♿ Accès limité'));
  actions.append(itineraire);
  if (horaires && surTelephone) {
    horaires.hidden = true;
    actions.append(bouton('Horaires', () => { horaires.hidden = !horaires.hidden; }));
  }
  if (p.osm_id) actions.append(lien('Voir sur OSM', `https://www.openstreetmap.org/${TYPES_OSM[p.osm_type]}/${p.osm_id}`));
  const titre = p.category === 'station' && p.name ? 'Gare de ' + p.name : p.name || type;
  return {titre, sousTitre, icone: p.category, corps, actions};
}

export function ouvrirFiche(maplibregl, map, objet) {
  fermer();
  const surTelephone = telephone();
  const {titre, sousTitre, icone, corps, actions} = contenu(objet, surTelephone);
  const fiche = el('div', surTelephone ? 'fiche feuille' : 'fiche');
  const tete = fiche.appendChild(el('header'));
  if (icone) {
    const image = tete.appendChild(el('img'));
    image.src = `icones/${icone}.svg`;
    image.alt = '';
  }
  const textes = tete.appendChild(el('div'));
  textes.append(el('h2', null, titre));
  if (sousTitre) textes.append(el('p', null, sousTitre));
  const croix = tete.appendChild(bouton('×', () => fermer()));
  croix.className = 'croix';
  croix.setAttribute('aria-label', 'Fermer');
  fiche.append(corps, actions);

  let popup = null;
  fermer = () => {
    fermer = () => {};
    popup?.remove();
    fiche.remove();
    objet.choisirLigne(null);
  };
  if (surTelephone) {
    document.body.append(fiche);
  } else {
    popup = new maplibregl.Popup({closeButton: false, closeOnClick: false, maxWidth: 'none'})
      .setLngLat(objet.lieu).setDOMContent(fiche).addTo(map);
  }
}
