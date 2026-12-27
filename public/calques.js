// Calques vectoriels posés sur le fond : POI, arrêts, entrées des bâtiments.
// Les données viennent de nancy-calques.pmtiles (scripts/calques.py).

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

async function icone(nom) {
  const image = new Image();
  image.src = `icones/${nom}.svg`;
  await image.decode();
  const taille = (nom === 'station' ? 30 : 20) * RATIO;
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

// Étiquette d'un arrêt : le nom (halo blanc) centré au-dessus de la rangée des lignes.
function etiquetteArret(nom, lignes) {
  const ecart = 3, hauteur = 16, marge = 4, halo = 4;
  const policeNom = `600 13px "${POLICE}"`, policeLigne = `600 11px "${POLICE}"`;
  const mesure = new OffscreenCanvas(1, 1).getContext('2d');
  mesure.font = policeNom;
  const largeurNom = mesure.measureText(nom).width;
  mesure.font = policeLigne;
  const largeurs = lignes.map(([ref]) => Math.max(hauteur, mesure.measureText(ref).width + 2 * marge));
  const rangee = largeurs.reduce((s, l) => s + l, 0) + ecart * Math.max(0, lignes.length - 1);
  const largeur = Math.ceil(Math.max(largeurNom, rangee) + 2 * halo);
  const haut = 18 + (lignes.length ? ecart + hauteur : 0);

  const c = new OffscreenCanvas(largeur * RATIO, haut * RATIO).getContext('2d');
  c.scale(RATIO, RATIO);
  c.textAlign = 'center';
  c.textBaseline = 'middle';
  c.font = policeNom;
  c.lineJoin = 'round';
  c.lineWidth = halo;
  c.strokeStyle = '#fff';
  c.strokeText(nom, largeur / 2, 9);
  c.fillStyle = '#1a1a1a';
  c.fillText(nom, largeur / 2, 9);

  c.font = policeLigne;
  let x = (largeur - rangee) / 2;
  lignes.forEach(([ref, couleur, texte], i) => {
    c.fillStyle = couleur;
    c.beginPath();
    c.roundRect(x, 18 + ecart, largeurs[i], hauteur, 4);
    c.fill();
    c.fillStyle = texte || couleurTexte(couleur);
    c.fillText(ref, x + largeurs[i] / 2, 18 + ecart + hauteur / 2 + 0.5);
    x += largeurs[i] + ecart;
  });
  return c.getImageData(0, 0, largeur * RATIO, haut * RATIO);
}

// Fenêtre d'information. Les textes viennent d'OSM : jamais interprétés comme du HTML.
function fiche(lignes) {
  const bloc = document.createElement('div');
  lignes.filter(Boolean).forEach((texte, i) => {
    const p = bloc.appendChild(document.createElement(i ? 'div' : 'strong'));
    p.textContent = texte;
  });
  return bloc;
}

export async function ajouterCalques(maplibregl, map, url) {
  const police = new FontFace(POLICE, 'url(fonts/SourceSans3-Semibold.otf)', {weight: '600'});
  document.fonts.add(await police.load());
  await Promise.all(Object.keys(CATEGORIES).map(async nom => map.addImage(nom, await icone(nom), {pixelRatio: RATIO})));

  map.setMissingStyleImageResolver(async id => {
    if (!id.startsWith('arret|') || map.hasImage(id)) return;
    const [, nom, lignes] = id.split('|');
    map.addImage(id, etiquetteArret(nom, JSON.parse(lignes)), {pixelRatio: RATIO});
  });

  map.addSource('calques', {type: 'vector', url: 'pmtiles://' + url});
  const couche = c => map.addLayer({source: 'calques', ...c});
  // Zooms MapLibre : un de moins que les zooms des tuiles du fond.
  couche({id: 'lignes', type: 'line', 'source-layer': 'lignes', layout: {'line-cap': 'round', 'line-join': 'round'},
    paint: {'line-color': ['get', 'colour'], 'line-width': 4, 'line-offset': ['*', ['get', 'decalage'], 4], 'line-opacity': 0.9}});
  couche({id: 'entrees', type: 'circle', 'source-layer': 'entrees', minzoom: 17.5, paint: {
    'circle-radius': ['interpolate', ['exponential', 2], ['zoom'], 18, ['case', ['==', ['get', 'principale'], 1], 4.5, 3.5],
      20, ['case', ['==', ['get', 'principale'], 1], 9, 7]],
    'circle-color': ['case', ['==', ['get', 'principale'], 1], '#4a4a4a', '#fff'],
    'circle-stroke-color': ['case', ['==', ['get', 'principale'], 1], '#fff', '#4a4a4a'],
    'circle-stroke-width': 1.5}});
  couche({id: 'poi', type: 'symbol', 'source-layer': 'poi', minzoom: 17, filter: ['!=', ['get', 'category'], 'station'],
    layout: {'icon-image': ['get', 'category'], 'icon-padding': 0}});
  couche({id: 'arrets', type: 'symbol', 'source-layer': 'arrets', minzoom: 15.5, layout: {
    'icon-image': ['concat', 'arret|', ['coalesce', ['get', 'name'], ''], '|', ['get', 'lignes']], 'icon-padding': 0}});
  couche({id: 'gare', type: 'symbol', 'source-layer': 'poi', filter: ['==', ['get', 'category'], 'station'],
    layout: {'icon-image': 'station', 'icon-allow-overlap': true}});

  const contenu = {
    poi: p => [p.name || CATEGORIES[p.category], p.name && CATEGORIES[p.category], p.opening_hours,
      p.wheelchair === 'yes' && 'Accessible en fauteuil roulant'],
    gare: p => [p.name ? 'Gare de ' + p.name : 'Gare'],
    arrets: p => [p.name || 'Arrêt', JSON.parse(p.lignes).map(l => l[0]).join(' · ')],
    lignes: p => ['Ligne ' + p.ref]
  };
  for (const [id, lignes] of Object.entries(contenu)) {
    map.on('click', id, e => new maplibregl.Popup().setLngLat(id === 'lignes' ? e.lngLat : e.features[0].geometry.coordinates)
      .setDOMContent(fiche(lignes(e.features[0].properties))).addTo(map));
    map.on('mouseenter', id, () => { map.getCanvas().style.cursor = 'pointer'; });
    map.on('mouseleave', id, () => { map.getCanvas().style.cursor = ''; });
  }

  for (const case_ of document.querySelectorAll('[data-calques]')) {
    const appliquer = () => case_.dataset.calques.split(' ').forEach(
      id => map.setLayoutProperty(id, 'visibility', case_.checked ? 'visible' : 'none'));
    case_.addEventListener('change', appliquer);
    appliquer();
  }
}
