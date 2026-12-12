// What game is running on this computer, by the names of running programs.
// The web app decides whether to tell anyone (only when its owner turned that on).
const { execFile } = require('child_process');

// Program file (lower case) → the game's name as people know it.
const GAMES = {
  'fortniteclient-win64-shipping.exe': 'Fortnite',
  'valorant-win64-shipping.exe': 'VALORANT',
  'cs2.exe': 'Counter-Strike 2',
  'csgo.exe': 'Counter-Strike: Global Offensive',
  'r5apex.exe': 'Apex Legends',
  'r5apex_dx12.exe': 'Apex Legends',
  'leagueoflegends.exe': 'League of Legends',
  'league of legends.exe': 'League of Legends',
  'dota2.exe': 'Dota 2',
  'overwatch.exe': 'Overwatch 2',
  'rocketleague.exe': 'Rocket League',
  'minecraft.windows.exe': 'Minecraft',
  'minecraftlauncher.exe': 'Minecraft',
  'robloxplayerbeta.exe': 'Roblox',
  'gta5.exe': 'Grand Theft Auto V',
  'gta5_enhanced.exe': 'Grand Theft Auto V',
  'playgta5.exe': 'Grand Theft Auto V',
  'rdr2.exe': 'Red Dead Redemption 2',
  'tslgame.exe': 'PUBG: BATTLEGROUNDS',
  'cod.exe': 'Call of Duty',
  'cod24-cod.exe': 'Call of Duty',
  'blackops6.exe': 'Call of Duty: Black Ops 6',
  'modernwarfare.exe': 'Call of Duty: Modern Warfare',
  'fc25.exe': 'EA SPORTS FC 25',
  'fc26.exe': 'EA SPORTS FC 26',
  'fc24.exe': 'EA SPORTS FC 24',
  'efootball.exe': 'eFootball',
  'eldenring.exe': 'ELDEN RING',
  'cyberpunk2077.exe': 'Cyberpunk 2077',
  'witcher3.exe': 'The Witcher 3',
  'bg3.exe': "Baldur's Gate 3",
  'bg3_dx11.exe': "Baldur's Gate 3",
  'helldivers2.exe': 'HELLDIVERS 2',
  'palworld-win64-shipping.exe': 'Palworld',
  'rainbowsix.exe': 'Rainbow Six Siege',
  'rainbowsix_be.exe': 'Rainbow Six Siege',
  'destiny2.exe': 'Destiny 2',
  'warframe.x64.exe': 'Warframe',
  'pathofexile.exe': 'Path of Exile',
  'pathofexile_x64.exe': 'Path of Exile',
  'pathofexile2.exe': 'Path of Exile 2',
  'diablo iv.exe': 'Diablo IV',
  'wow.exe': 'World of Warcraft',
  'hearthstone.exe': 'Hearthstone',
  'genshinimpact.exe': 'Genshin Impact',
  'starrail.exe': 'Honkai: Star Rail',
  'zenlesszonezero.exe': 'Zenless Zone Zero',
  'fallguys_client_game.exe': 'Fall Guys',
  'deadbydaylight-win64-shipping.exe': 'Dead by Daylight',
  'among us.exe': 'Among Us',
  'terraria.exe': 'Terraria',
  'stardew valley.exe': 'Stardew Valley',
  'factorio.exe': 'Factorio',
  'rust.exe': 'Rust',
  'rustclient.exe': 'Rust',
  'dayz_x64.exe': 'DayZ',
  'arma3_x64.exe': 'Arma 3',
  'thefinals.exe': 'THE FINALS',
  'marvel-win64-shipping.exe': 'Marvel Rivals',
  'deltaforce-win64-shipping.exe': 'Delta Force',
  'escapefromtarkov.exe': 'Escape from Tarkov',
  'forzahorizon5.exe': 'Forza Horizon 5',
  'forzahorizon4.exe': 'Forza Horizon 4',
  'f1_24.exe': 'F1 24',
  'f1_25.exe': 'F1 25',
  'nba2k25.exe': 'NBA 2K25',
  'nba2k26.exe': 'NBA 2K26',
  'tekken8.exe': 'TEKKEN 8',
  'streetfighter6.exe': 'Street Fighter 6',
  'mk1.exe': 'Mortal Kombat 1',
  'sekiro.exe': 'Sekiro',
  'darksoulsiii.exe': 'Dark Souls III',
  'monsterhunterwilds.exe': 'Monster Hunter Wilds',
  'monsterhunterworld.exe': 'Monster Hunter: World',
  're4.exe': 'Resident Evil 4',
  'subnautica.exe': 'Subnautica',
  'valheim.exe': 'Valheim',
  'phasmophobia.exe': 'Phasmophobia',
  'lethal company.exe': 'Lethal Company',
  'repo.exe': 'R.E.P.O.',
  'deeprockgalactic.exe': 'Deep Rock Galactic',
  'fsd-win64-shipping.exe': 'Deep Rock Galactic',
  'satisfactory.exe': 'Satisfactory',
  'cities.exe': 'Cities: Skylines',
  'civilizationvi.exe': 'Civilization VI',
  'ageofempires2de.exe': 'Age of Empires II',
  'aoe2de_s.exe': 'Age of Empires II',
  'eurotrucks2.exe': 'Euro Truck Simulator 2',
  'americantrucks.exe': 'American Truck Simulator',
  'thesims4.exe': 'The Sims 4',
  'ts4_x64.exe': 'The Sims 4',
  'hogwartslegacy.exe': 'Hogwarts Legacy',
  'starfield.exe': 'Starfield',
  'skyrimse.exe': 'Skyrim',
  'fallout4.exe': 'Fallout 4',
  'acshadows.exe': "Assassin's Creed Shadows",
  'acvalhalla.exe': "Assassin's Creed Valhalla",
  'sons of the forest.exe': 'Sons of the Forest',
  'brawlhalla.exe': 'Brawlhalla',
  'osu!.exe': 'osu!',
  'geometrydash.exe': 'Geometry Dash',
  'hollow_knight.exe': 'Hollow Knight',
  'hollow knight silksong.exe': 'Hollow Knight: Silksong',
  'cuphead.exe': 'Cuphead',
  'it takes two.exe': 'It Takes Two',
  'splitfiction.exe': 'Split Fiction',
  'pubg.exe': 'PUBG: BATTLEGROUNDS',
  'battlefield6.exe': 'Battlefield 6',
  'bf2042.exe': 'Battlefield 2042',
  'naraka.exe': 'NARAKA: BLADEPOINT',
  'wuthering waves.exe': 'Wuthering Waves',
};

// Every running program's file name, lower case.
function running() {
  return new Promise((resolve) => {
    execFile('tasklist', ['/fo', 'csv', '/nh'], { windowsHide: true, maxBuffer: 8 * 1024 * 1024 }, (err, out) => {
      if (err) return resolve([]);
      resolve(out.split(/\r?\n/).map((line) => (line.match(/^"([^"]+)"/) || [])[1]?.toLowerCase()).filter(Boolean));
    });
  });
}

/** The game running now, or null. */
async function currentGame() {
  for (const name of await running()) {
    if (GAMES[name]) return GAMES[name];
  }
  return null;
}

/**
 * Every 30 seconds tells the page what is running: when it changes, and again
 * every minute while a game is on, so it stays fresh for friends.
 */
function watchGames(win) {
  let sent;
  let sentAt = 0;
  const tell = (game) => {
    if (win.isDestroyed()) return;
    win.webContents
      .executeJavaScript(`window.dardashaPcGame && window.dardashaPcGame(${JSON.stringify(game)})`)
      .then(() => {
        sent = game;
        sentAt = Date.now();
      })
      .catch(() => {});
  };
  const look = async () => {
    const game = await currentGame();
    if (game !== sent || (game && Date.now() - sentAt > 60_000)) tell(game);
  };
  const timer = setInterval(look, 30_000);
  win.webContents.on('did-finish-load', () => {
    sent = undefined;
    setTimeout(look, 5_000);
  });
  win.on('closed', () => clearInterval(timer));
}

module.exports = { watchGames, currentGame };
