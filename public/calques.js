// Calques vectoriels posés sur le fond : POI, arrêts, entrées des bâtiments.
// Les données viennent de nancy-calques.pmtiles (scripts/calques.py).
import {ouvrirFiche} from './fiches.js';

const CATEGORIES = {
  cafe: 'Café', restaurant: 'Restaurant', fast_food: 'Restauration rapide', bar: 'Bar', beer: 'Pub', ice_cream: 'Glacier',
  shop: 'Commerce', bakery: 'Boulangerie', grocery: 'Alimentation', convenience: 'Supérette', clothing: 'Vêtements',
  shoe: 'Chaussures', hairdresser: 'Coiffeur', florist: 'Fleuriste', optician: 'Opticien', jewelry: 'Bijouterie',
  alcohol: 'Caviste', mobile_phone: 'Téléphonie', confectionery: 'Confiserie', hardware: 'Bricolage',
  pharmacy: 'Pharmacie', doctor: 'Médecin', dentist: 'Dentiste', bank: 'Banque', post: 'Poste', police: 'Police',
  town_hall: 'Mairie', lodging: 'Hébergement', place_of_worship: 'Lieu de culte', cinema: 'Cinéma', theatre: 'Théâtre',
  library: 'Bibliothèque', museum: 'Musée', art_gallery: 'Galerie d’art', station: 'Gare'
};
const POLICE = 'Source Sans 3';
const RATIO = 2; // images dessinées en double résolution
const RATIO_ICONE = 3; // marge pour l'agrandissement au survol
const FONCE = '#1f2a44';
const ZOOM_BADGES = 19; // zoom MapLibre

async function chargerImage(src) {
  const image = new Image();
  image.src = src;
  await image.decode();
  return image;
}

// Couleur de chaque catégorie et son pictogramme sans la pastille, pour les badges.
const BADGES = {};
async function preparerBadge(nom) {
  const svg = await (await fetch(`icones/${nom}.svg`)).text();
  const couleur = /<circle[^>]*fill="([^"]+)"/.exec(svg)?.[1] ?? FONCE;
  const pictogramme = await chargerImage('data:image/svg+xml,' + encodeURIComponent(svg.replace(/<circle[^>]*\/>/, '')));
  BADGES[nom] = {couleur, pictogramme};
}

// Badge à bouts ronds : le pictogramme à gauche, le nom à sa droite.
function badge(categorie, nom) {
  const {couleur, pictogramme} = BADGES[categorie];
  const haut = 20, bord = 1, police = `600 12px "${POLICE}"`;
  const texte = nom.length > 30 ? nom.slice(0, 29).trimEnd() + '…' : nom;
  const mesure = new OffscreenCanvas(1, 1).getContext('2d');
  mesure.font = police;
  const largeur = Math.ceil(haut + mesure.measureText(texte).width + 8);
  const c = new OffscreenCanvas((largeur + 2 * bord) * RATIO_ICONE, (haut + 2 * bord) * RATIO_ICONE).getContext('2d');
  c.scale(RATIO_ICONE, RATIO_ICONE);
  c.fillStyle = couleur;
  c.strokeStyle = '#fff';
  c.lineWidth = 1.5;
  c.beginPath();
  c.roundRect(bord, bord, largeur, haut, haut / 2);
  c.fill();
  c.stroke();
  c.drawImage(pictogramme, bord, bord, haut, haut);
  c.fillStyle = '#fff';
  c.font = police;
  c.textBaseline = 'middle';
  c.fillText(texte, bord + haut, bord + haut / 2 + 0.5);
  return c.getImageData(0, 0, c.canvas.width, c.canvas.height);
}

async function icone(nom) {
  const image = await chargerImage(`icones/${nom}.svg`);
  const taille = (nom === 'station' ? 30 : 20) * RATIO_ICONE;
  const toile = new OffscreenCanvas(taille, taille).getContext('2d');
  toile.drawImage(image, 0, 0, taille, taille);
  return toile.getImageData(0, 0, taille, taille);
}

// Texte lisible sur la couleur de la ligne.
function couleurTexte(fond) {
  const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(fond);
  if (!m) return '#fff';
  const [r, v, b] = m.slice(1).map(h => parseInt(h, 16));
  return 0.299 * r + 0.587 * v + 0.114 * b > 160 ? '#000' : '#fff';
}

// Panneau d'une station : nom sur fond foncé, pastilles des lignes, pied posé sur la station.
function panneauStation(nom, lignes) {
  const marge = 6, ecart = 3, pastille = 16, enTete = 21, pied = 12, rayon = 4, parRangee = 6;
  const policeNom = `600 13px "${POLICE}"`, policeLigne = `600 11px "${POLICE}"`;
  const mesure = new OffscreenCanvas(1, 1).getContext('2d');
  mesure.font = policeLigne;
  const rangees = [];
  lignes.forEach(([ref, couleur, texte], i) => {
    if (i % parRangee === 0) rangees.push([]);
    rangees.at(-1).push({ref, couleur, texte, largeur: Math.max(pastille, mesure.measureText(ref).width + 8)});
  });
  const largeurRangee = r => r.reduce((s, p) => s + p.largeur, 0) + ecart * (r.length - 1);
  mesure.font = policeNom;
  const largeur = Math.ceil(Math.max(mesure.measureText(nom).width + 4, ...rangees.map(largeurRangee)) + 2 * marge);
  const corps = rangees.length ? rangees.length * (pastille + ecart) + 5 : 0;
  const haut = enTete + corps;
  const bord = 6, total = haut + pied + rayon + bord; // bord : place de l'ombre

  const c = new OffscreenCanvas((largeur + 2 * bord) * RATIO, (total + bord) * RATIO).getContext('2d');
  c.scale(RATIO, RATIO);
  c.translate(bord, bord);
  c.save();
  c.shadowColor = 'rgba(0,0,0,.35)';
  c.shadowBlur = 8;
  c.shadowOffsetY = 3;
  c.fillStyle = '#fff';
  c.beginPath();
  c.roundRect(0, 0, largeur, haut, 7);
  c.fill();
  c.restore();
  c.fillStyle = FONCE;
  c.beginPath();
  c.roundRect(0, 0, largeur, enTete, corps ? [7, 7, 0, 0] : 7);
  c.fill();
  c.fillRect(largeur / 2 - 1, haut, 2, pied);
  c.beginPath();
  c.arc(largeur / 2, haut + pied, rayon, 0, 2 * Math.PI);
  c.fill();
  c.strokeStyle = '#fff';
  c.lineWidth = 2;
  c.stroke();

  c.textAlign = 'center';
  c.textBaseline = 'middle';
  c.fillStyle = '#fff';
  c.font = policeNom;
  c.fillText(nom, largeur / 2, enTete / 2 + 0.5);
  c.font = policeLigne;
  rangees.forEach((rangee, n) => {
    let x = (largeur - largeurRangee(rangee)) / 2;
    const y = enTete + 4 + n * (pastille + ecart);
    for (const {ref, couleur, texte, largeur: l} of rangee) {
      c.fillStyle = couleur;
      c.beginPath();
      c.roundRect(x, y, l, pastille, 4);
      c.fill();
      c.fillStyle = texte || couleurTexte(couleur);
      c.fillText(ref, x + l / 2, y + pastille / 2 + 0.5);
      x += l + ecart;
    }
  });
  return c.getImageData(0, 0, c.canvas.width, c.canvas.height);
}

// Rubans : largeur et écartement selon le zoom.
const selonZoom = expression => ['interpolate', ['linear'], ['zoom'],
  14, expression(0.5), 17, expression(1), 20, expression(1.7)];
const LARGEUR = 2.6, ECART = 3.6;

export async function ajouterCalques(maplibregl, map, url) {
  const police = new FontFace(POLICE, 'url(fonts/SourceSans3-Semibold.otf)', {weight: '600'});
  document.fonts.add(await police.load());
  await Promise.all(Object.keys(CATEGORIES).map(async nom => {
    map.addImage(nom, await icone(nom), {pixelRatio: RATIO_ICONE});
    await preparerBadge(nom);
  }));

  map.setMissingStyleImageResolver(async id => {
    if (map.hasImage(id)) return;
    if (id.startsWith('badge|')) {
      const [, categorie, ...nom] = id.split('|');
      if (BADGES[categorie]) map.addImage(id, badge(categorie, nom.join('|')), {pixelRatio: RATIO_ICONE});
      return;
    }
    if (!id.startsWith('station|')) return;
    const [, nom, lignes] = id.split('|');
    map.addImage(id, panneauStation(nom, JSON.parse(lignes)), {pixelRatio: RATIO});
  });

  map.addSource('calques', {type: 'vector', url: 'pmtiles://' + url});
  const couche = c => map.addLayer({source: 'calques', ...c});
  // Zooms MapLibre : un de moins que les zooms des tuiles du fond.
  const ruban = (id, couleur, largeur, filtre) => couche({id, type: 'line', 'source-layer': 'lignes',
    ...(filtre && {filter: filtre}), layout: {'line-cap': 'round', 'line-join': 'round'},
    paint: {'line-color': couleur, 'line-width': selonZoom(z => largeur * z),
      'line-offset': selonZoom(z => ['*', ['get', 'decalage'], ECART * z])}});
  ruban('lignes-fond', '#fff', LARGEUR + 2);
  ruban('lignes', ['get', 'colour'], LARGEUR);
  ruban('ligne-choisie', ['get', 'colour'], 2 * LARGEUR, ['==', ['get', 'ref'], '']);
  couche({id: 'entrees', type: 'circle', 'source-layer': 'entrees', minzoom: 17.5, paint: {
    'circle-radius': ['interpolate', ['exponential', 2], ['zoom'], 18, ['case', ['==', ['get', 'principale'], 1], 4.5, 3.5],
      20, ['case', ['==', ['get', 'principale'], 1], 9, 7]],
    'circle-color': ['case', ['==', ['get', 'principale'], 1], '#4a4a4a', '#fff'],
    'circle-stroke-color': ['case', ['==', ['get', 'principale'], 1], '#fff', '#4a4a4a'],
    'circle-stroke-width': 1.5}});
  couche({id: 'poi', type: 'symbol', 'source-layer': 'poi', minzoom: 17, filter: ['!=', ['get', 'category'], 'station'],
    // à très fort zoom, les points restent tous affichés : les badges nommés passent par-dessus
    layout: {'icon-image': ['get', 'category'], 'icon-padding': 0,
      'icon-allow-overlap': ['step', ['zoom'], false, ZOOM_BADGES, true],
      'icon-ignore-placement': ['step', ['zoom'], false, ZOOM_BADGES, true]}});
  // Badge : son demi-cercle gauche recouvre le point. S'il en gêne un autre, seul le point reste.
  couche({id: 'badges', type: 'symbol', 'source-layer': 'poi', minzoom: ZOOM_BADGES,
    filter: ['all', ['!=', ['get', 'category'], 'station'], ['!=', ['coalesce', ['get', 'name'], ''], '']],
    layout: {'icon-image': ['concat', 'badge|', ['get', 'category'], '|', ['get', 'name']], 'icon-anchor': 'left',
      'icon-offset': [-11, 0], 'icon-padding': 0}});
  couche({id: 'quais', type: 'circle', 'source-layer': 'quais', minzoom: 16, paint: {
    'circle-radius': 4, 'circle-color': '#fff', 'circle-stroke-color': FONCE, 'circle-stroke-width': 3}});
  // Les stations les mieux desservies passent en premier quand les panneaux se gênent.
  couche({id: 'arrets', type: 'symbol', 'source-layer': 'arrets', minzoom: 15.5, layout: {
    'icon-image': ['concat', 'station|', ['get', 'name'], '|', ['get', 'lignes']], 'icon-anchor': 'bottom',
    'icon-offset': [0, 10], 'icon-padding': 0, 'symbol-sort-key': ['-', 0, ['get', 'nombre']]}});
  couche({id: 'gare', type: 'symbol', 'source-layer': 'poi', filter: ['==', ['get', 'category'], 'station'],
    layout: {'icon-image': 'station', 'icon-allow-overlap': true}});

  // Survol d'un commerce ou de la gare : la même icône, agrandie d'un coup, sans transition.
  const AUCUN = ['==', ['get', 'category'], ''];
  couche({id: 'survol', type: 'symbol', 'source-layer': 'poi', maxzoom: ZOOM_BADGES, filter: AUCUN,
    layout: {'icon-image': ['get', 'category'], 'icon-size': 1.4, 'icon-allow-overlap': true, 'icon-ignore-placement': true}});
  for (const id of ['poi', 'gare']) {
    map.on('mousemove', id, e => {
      const [lon, lat] = e.features[0].geometry.coordinates;
      const {category, osm_id = 0} = e.features[0].properties;
      // sans identifiant OSM, la distance départage deux icônes de même catégorie
      map.setFilter('survol', ['all', ['==', ['get', 'category'], category], ['==', ['coalesce', ['get', 'osm_id'], 0], osm_id],
        ['<', ['distance', {type: 'Point', coordinates: [lon, lat]}], 1]]);
    });
    map.on('mouseleave', id, () => map.setFilter('survol', AUCUN));
  }

  // Tracé choisi depuis une fiche : mis en avant, les autres s'effacent. null : retour à la normale.
  const caseLignes = document.querySelector('[data-calques~="lignes"]');
  function choisirLigne(ref) {
    map.setFilter('ligne-choisie', ['==', ['get', 'ref'], ref ?? '']);
    for (const id of ['lignes', 'lignes-fond']) {
      map.setPaintProperty(id, 'line-opacity', ref ? 0.2 : 1);
      map.setLayoutProperty(id, 'visibility', ref || caseLignes.checked ? 'visible' : 'none');
    }
  }

  const cliquables = ['gare', 'arrets', 'quais', 'badges', 'poi', 'lignes'];
  map.on('click', e => {
    // en comparaison, les calques sont masqués à droite du séparateur (vue.js)
    if (e.point.x > Number(map.getContainer().dataset.coupe ?? Infinity)) return;
    const objets = map.queryRenderedFeatures(e.point, {layers: cliquables});
    if (!objets.length) return;
    // le premier de la liste des calques cliquables l'emporte
    objets.sort((a, b) => cliquables.indexOf(a.layer.id) - cliquables.indexOf(b.layer.id));
    const {layer, properties, geometry} = objets[0];
    const lieu = layer.id === 'lignes' ? e.lngLat.toArray() : geometry.coordinates;
    ouvrirFiche(maplibregl, map, {calque: layer.id === 'badges' ? 'poi' : layer.id, p: properties, lieu, categories: CATEGORIES,
      couleurTexte, choisirLigne});
  });
  for (const id of cliquables) {
    map.on('mouseenter', id, () => { map.getCanvas().style.cursor = 'pointer'; });
    map.on('mouseleave', id, () => { map.getCanvas().style.cursor = ''; });
  }

  for (const case_ of document.querySelectorAll('[data-calques]')) {
    const appliquer = () => case_.dataset.calques.split(' ').forEach(
      id => map.setLayoutProperty(id, 'visibility', case_.checked ? 'visible' : 'none'));
    case_.addEventListener('change', () => { map.setFilter('survol', AUCUN); appliquer(); });
    appliquer();
  }
}
