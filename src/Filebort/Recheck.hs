-- | A check of the naming against names already given: for every file
-- the database says was renamed (it keeps the name and the folder the
-- rename stage gave it), the name is worked out again from what the
-- database holds today and set beside the one kept.
--
-- Nothing is written, to the database or to a file. It is how the
-- port is tried on a whole library that uniDork named, without waiting
-- for a new download: where the two names are the same, this program
-- names that file as uniDork named it.
--
-- A name can differ for reasons that are not the port's: the format
-- was another when the file was renamed, or TMDB's title or year for
-- it has been fetched again since. The report shows both names so the
-- reason can be seen.
module Filebort.Recheck
  ( Verdict (..)
  , verdict
  , checkNames
  ) where

import Control.Monad (forM_, unless, when)
import Data.IORef
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Database (Store, int, lead, n, optInt, query, txt)
import Filebort.Naming
import Filebort.Stages (Config (..))
import Filebort.VideoFacts (probedFromJson)

data Verdict = Same | FolderDiffers | NameDiffers | BothDiffer
  deriving stock (Eq, Show)

-- | The folder and name kept, against the folder and name worked out.
verdict :: (Text, Text) -> (Text, Text) -> Verdict
verdict (keptFolder, keptName) (folder, name)
  | keptFolder == folder && keptName == name = Same
  | keptName == name = FolderDiffers
  | keptFolder == folder = NameDiffers
  | otherwise = BothDiffer

-- | The last `k` parts of a path, joined again.
lastParts :: Int -> Text -> Text
lastParts k = T.intercalate "/" . reverse . take k . reverse . filter (not . T.null) . T.splitOn "/"

data Count = Count { same, folderOnly, nameOnly, both, unread, shown' :: !Int }

-- | Every renamed movie, then every renamed episode file. `limit` is
-- how many differences are shown of each kind of media.
checkNames :: Config -> Store -> Int -> IO ()
checkNames cfg store limit = do
  case splitMovieFormat (cMovieFormat cfg) of
    Left why -> cSay cfg ("[check-names] movies: " <> why)
    Right fmt -> do
      tally <- newIORef (Count 0 0 0 0 0 0)
      let go after = do
            rows <- query store [ n after ] "SELECT DISTINCT ON (f.file_id) f.file_id, f.original_path, f.probe_json, f.proposed_folder, f.proposed_name, m.tmdb_id, m.imdb_id, m.title, m.year FROM files f JOIN associations a ON a.file_id = f.file_id JOIN movies m ON m.tmdb_id = a.tmdb_id, _in WHERE f.media_kind = 'movie' AND f.stage IN ('buffer', 'library') AND f.proposed_name IS NOT NULL AND f.proposed_folder IS NOT NULL AND f.file_id > c1::bigint ORDER BY f.file_id, a.confidence DESC LIMIT 500"
            unless (null rows) $ do
              forM_ rows $ \case
                [ i, path, probe, keptFolder, keptName, tmdb, imdb, title, year ] -> case probedFromJson (fromMaybe "" probe) of
                  Left _ -> modifyIORef' tally (\c -> c { unread = unread c + 1 })
                  Right p ->
                    let (folder, file) = movieTarget fmt (Movie (int tmdb) (decodeUtf8With lenientDecode <$> imdb) (txt title) (optInt year) 0) p
                        name = T.dropEnd (T.length (fileExt (txt path))) file
                     in judge tally (int i) (lastParts 1 (txt keptFolder), txt keptName) (folder, name)
                _ -> pure ()
              go (int (lead (last rows)))
      go (0 :: Int)
      report "movies" tally
  case splitTvFormat (cTvFormat cfg) of
    Left _ -> cSay cfg "[check-names] tv: the TV format must be exactly show/season/file"
    Right fmt -> do
      tally <- newIORef (Count 0 0 0 0 0 0)
      let go after = do
            ids <- query store [ n after ] "SELECT DISTINCT f.file_id FROM files f JOIN episode_associations a ON a.file_id = f.file_id, _in WHERE f.media_kind = 'episode' AND f.stage IN ('buffer', 'library') AND f.proposed_name IS NOT NULL AND f.proposed_folder IS NOT NULL AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 200"
            unless (null ids) $ do
              let upTo = int (lead (last ids))
              rows <- query store [ n after, n upTo ] "SELECT f.file_id, f.original_path, f.probe_json, f.proposed_folder, f.proposed_name, s.name, s.first_air_year, a.season, a.episode, e.title FROM files f JOIN episode_associations a ON a.file_id = f.file_id JOIN shows s ON s.tmdb_show_id = a.tmdb_show_id JOIN episodes e ON e.tmdb_show_id = a.tmdb_show_id AND e.season = a.season AND e.episode = a.episode, _in WHERE f.media_kind = 'episode' AND f.stage IN ('buffer', 'library') AND f.proposed_name IS NOT NULL AND f.proposed_folder IS NOT NULL AND f.file_id > c1::bigint AND f.file_id <= c2::bigint ORDER BY f.file_id, a.season, a.episode"
              forM_ (grouped rows) (episode fmt tally)
              go upTo
          grouped [] = []
          grouped (r : rest) = let (mine, others) = span ((== lead r) . lead) rest in (r : mine) : grouped others
      go (0 :: Int)
      report "tv" tally
  where
    episode fmt tally rows = case rows of
      [ i, path, probe, keptFolder, keptName, name, year, season, _, _ ] : _ -> case probedFromJson (fromMaybe "" probe) of
        Left _ -> modifyIORef' tally (\c -> c { unread = unread c + 1 })
        Right p ->
          let job = Job (txt name) (optInt year) (int season) [ (int e, txt title) | [ _, _, _, _, _, _, _, _, e, title ] <- rows ]
              (showF, seasonF, file) = episodeTarget fmt job p
           in judge tally (int i) (lastParts 2 (txt keptFolder), txt keptName) (showF <> "/" <> seasonF, T.dropEnd (T.length (fileExt (txt path))) file)
      _ -> pure ()
    judge :: IORef Count -> Int -> (Text, Text) -> (Text, Text) -> IO ()
    judge tally file kept made = do
      let v = verdict kept made
      modifyIORef' tally $ \c -> case v of
        Same -> c { same = same c + 1 }
        FolderDiffers -> c { folderOnly = folderOnly c + 1 }
        NameDiffers -> c { nameOnly = nameOnly c + 1 }
        BothDiffer -> c { both = both c + 1 }
      c <- readIORef tally
      when (v /= Same && shown' c < limit) $ do
        modifyIORef' tally (\x -> x { shown' = shown' x + 1 })
        cSay cfg ("  file " <> show file <> ": " <> (case v of FolderDiffers -> "the folder differs"; NameDiffers -> "the name differs"; _ -> "the folder and the name differ"))
        cSay cfg ("    kept: " <> T.unpack (fst kept) <> "/" <> T.unpack (snd kept))
        cSay cfg ("    now:  " <> T.unpack (fst made) <> "/" <> T.unpack (snd made))
    report :: String -> IORef Count -> IO ()
    report kind tally = do
      c <- readIORef tally
      let differing = folderOnly c + nameOnly c + both c
      cSay cfg ("[check-names] " <> kind <> ": " <> show (same c + differing) <> " renamed file(s) checked, " <> show (same c) <> " the same, " <> show differing <> " differ (" <> show (folderOnly c) <> " in the folder, " <> show (nameOnly c) <> " in the name, " <> show (both c) <> " in both)" <> (if unread c > 0 then ", " <> show (unread c) <> " with a probe that could not be read" else "") <> (if differing > shown' c then ". " <> show (shown' c) <> " shown; --show=N shows more" else ""))
