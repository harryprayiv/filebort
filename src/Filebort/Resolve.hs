-- | Deciding which movie or which episodes a file is.
--
-- Ported from uniDork's Resolve.resolveOne, Tmdb.pickBestWithRuntime
-- and runtimeWinner, Tv.Resolve.resolveOne and resolveShowPick. The
-- order of what is believed is uniDork's:
--
--   a movie   the TMDB id in an NFO beside it; else a title and year,
--             from the NFO or read out of the file's name, searched
--             for and scored (in that year, and if TMDB has nothing
--             there, in any year, and if it has nothing there either,
--             by what the title has after its series' name: see
--             `byName`). Candidates tied at the best score are
--             settled by the one whose running time is within fifteen
--             minutes of the file's, and failing that by popularity.
--   a show    the id in a tvshow.nfo; a {tmdb-N} tag in a folder name;
--             an IMDB id from an NFO or an {imdb-ttN} tag; else the
--             title searched for and scored.
--
-- Nothing here reads a disk or a database. TMDB is `Api`.
module Filebort.Resolve
  ( MovieHint (..)
  , MovieOutcome (..)
  , resolveMovie
  , tooShortFor
  , ShowHint (..)
  , EpisodeOutcome (..)
  , resolveEpisode
  , seasonsSaid
  ) where

import Data.Maybe (isNothing)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Episode
import Filebort.Naming (Job (..), Movie (..), basenameNoExt)
import Filebort.Release
import Filebort.Tmdb (Api (..), Series (..))

-- | What an NFO beside a movie says.
data MovieHint = MovieHint
  { hTitle :: !(Maybe Text)
  , hYear :: !(Maybe Int)
  , hTmdb :: !(Maybe Int)
  }
  deriving stock (Eq, Show)

data MovieOutcome
  = MovieResolved !Movie !Int !Text
  -- ^ the movie, the confidence, and how: "nfo_id" or "title_year"
  | MovieNoHint
  -- ^ no id, and no title and year to search for
  | MovieNoResults
  | MovieAmbiguous ![(Candidate, Int)]
  | MovieTooShort !Candidate !Int !Int
  -- ^ the title and year are this movie's, and the file runs for less
  -- than a fifth of it: the movie, the file's minutes and the movie's
  | MovieError !String
  deriving stock (Eq, Show)

-- | The file's name, how long it runs in seconds, and its hints.
resolveMovie :: Api -> Text -> Double -> MovieHint -> IO MovieOutcome
resolveMovie api fileName seconds hint = case hTmdb hint of
  Just ident -> either (const (MovieError "details fetch failed")) (\m -> MovieResolved m 100 "nfo_id") <$> movieDetails api ident
  Nothing -> case wanted of
    Nothing -> pure MovieNoHint
    Just p -> do
      inYear <- searchMovies api (rTitle p) (rYear p)
      -- TMDB's year is the year of a movie's first release anywhere,
      -- which is often a year off the one in a file's name. A title
      -- it has nothing for in that year is asked for again in any
      -- year (a year of 0), and the year is weighed like any other:
      -- the same title a year off scores 40 and is enough, the same
      -- title further off scores 30 and is left to be picked by hand.
      found <- case inYear of
        Right [] -> searchMovies api (rTitle p) 0
        other -> pure other
      case found of
        Left why -> pure (MovieError why)
        Right [] | name : _ <- namesAfterSeries (rTitle p) -> byName p { rTitle = name }
        Right candidates -> do
          let scored = scoreMovies p candidates
          picked <- pick scored
          case picked of
            Just (c, s) -> taken c s
            Nothing -> pure (if null scored then MovieNoResults else MovieAmbiguous scored)
  where
    -- A file that runs for less than a fifth of the movie it is named
    -- for is a sample of it, or something else. It is not matched by
    -- its name; the movie is kept as an offer (TooShortToBeTheMovie).
    taken c s = do
      d <- movieDetails api (cId c)
      pure $ case d of
        Left _ -> MovieError "details fetch failed"
        Right m
          | tooShortFor (mRuntime m) seconds -> MovieTooShort c fileMinutes (mRuntime m)
          | otherwise -> MovieResolved m s "title_year"
    -- "Series: Name" where TMDB has nothing for the whole of it. The
    -- name alone can be many movies' ("The Return"), so an answer is
    -- taken only when its title, its year and its running time are all
    -- the file's and no other answer's are. The rest are offered,
    -- under the score that is enough.
    byName p = do
      found <- searchMovies api (rTitle p) (rYear p)
      case found of
        Left why -> pure (MovieError why)
        Right candidates -> do
          fits <- filterM' within [ (c, ()) | c <- candidates, sameTitle (rTitle p) c, releaseYear (cDate c) == Just (rYear p) ]
          case fits of
            [ (only, ()) ] -> taken only scoreThreshold
            _ | null candidates -> pure MovieNoResults
            _ -> pure (MovieAmbiguous [ (c, min 30 (scoreMovie p Nothing c)) | c <- candidates ])
    wanted = case (hTitle hint, hYear hint) of
      (Just t, Just y) -> Just (Parsed (plainMarks t) y)
      _ -> parseReleaseName (basenameNoExt fileName)
    fileMinutes = (if seconds < 0 then 0 else floor seconds) `div` 60 :: Int
    pick scored = case tiedAtBest scored of
      Nothing -> pure Nothing
      Just (_, [ only ]) -> pure (Just only)
      Just (_, tied) -> do
        fits <- filterM' within tied
        pure $ case fits of
          [ only ] -> Just only
          _ -> resolveTie cPopularity tied
    within (c, _) = do
      d <- movieDetails api (cId c)
      pure $ case d of
        Right m -> mRuntime m /= 0 && abs (mRuntime m - fileMinutes) <= 15
        Left _ -> False
    filterM' f = fmap concat . mapM (\x -> (\keep -> [ x | keep ]) <$> f x)

-- | Whether a file of so many seconds is too short to be a movie of so
-- many minutes: under a fifth of it. Nothing is too short for a movie
-- with no runtime, and a file whose length is not known is not judged.
-- The halves and thirds of a movie in several files are well over it.
tooShortFor :: Int -> Double -> Bool
tooShortFor runtimeMinutes seconds = runtimeMinutes > 0 && seconds > 0 && seconds * 5 < fromIntegral runtimeMinutes * 60

-- | What the folders and NFOs around a TV file say.
data ShowHint = ShowHint
  { sTitle :: !(Maybe Text)
  , sYear :: !(Maybe Int)
  , sTmdb :: !(Maybe Int)
  , sImdb :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

data EpisodeOutcome
  = EpisodeResolved !Int !Job !Int !Text
  -- ^ the show's id, the job, the confidence, and how: "nfo_id",
  -- "folder_tag", "imdb_find" or "title_year"
  | NoEpisodeRef
  | NoShowHint
  | NoShowMatch !String
  | ShowDetailsFailed !Int !String
  | SeasonFailed !Int !Int !String
  | EpisodeMissing !Int !Int ![Int]
  | SeasonUnknown !Int !Text ![Int] !Int
  -- ^ the show's id and name, the episodes the name gives, and how
  -- many seasons the show has: the name has no season in it and the
  -- show has more than one, or none TMDB lists
  deriving stock (Eq, Show)

-- | How many seasons a show has, for a file whose name gives none.
seasonsSaid :: Int -> String
seasonsSaid k = if k == 0 then "has no season in what TMDB says of it" else "has " <> show k <> " seasons"

-- | The file's name, the whole path it is at, and its hints.
resolveEpisode :: Api -> Text -> Text -> ShowHint -> IO EpisodeOutcome
resolveEpisode api fileName fullPath hint = case refData of
  Nothing -> pure NoEpisodeRef
  Just (want, fileTitle) -> do
    picked <- case direct of
      Just found -> pure (Right found)
      Nothing -> byImdbOrTitle fileTitle
    case picked of
      Left o -> pure o
      Right (ident, confidence, source) -> do
        details <- showDetails api ident
        case details of
          Left why -> pure (ShowDetailsFailed ident why)
          -- A name with an episode and no season is that episode of
          -- the show's one season, and of no season when the show has
          -- several (.inference/filebort.allium, EpisodeWithoutSeason).
          Right series -> case (want, sSeasons series) of
            (Right r, _) -> placed ident series confidence source r
            (Left eps, [ only ]) -> placed ident series confidence source (Ref only eps)
            (Left eps, several) -> pure (SeasonUnknown ident (sName series) eps (length several))
  where
    name = basenameNoExt fileName
    folders = foldersOfPath fullPath
    placed ident series confidence source r = do
      got <- seasonOf api ident (season r)
      pure $ case got of
        Left why -> SeasonFailed ident (season r) why
        Right eps ->
          let missing = [ e | e <- episodes r, isNothing (lookup e eps) ]
           in if null missing
                then EpisodeResolved ident (Job (sName series) (sFirstAired series) (season r) [ (e, t) | e <- episodes r, Just t <- [ lookup e eps ] ]) confidence source
                else EpisodeMissing ident (season r) missing
    -- a season and its episodes, or the episodes alone
    refData = case parseEpisodeName name of
      Just p -> Just (Right (ref p), titlePrefix p)
      Nothing -> case leadingPair name of
        -- "1-10 Title": the show is the folder's
        Just r -> Just (Right r, Nothing)
        Nothing -> case refFromFolders folders name of
          Just r -> Just (Right r, looseEpisode name >>= lTitle)
          Nothing -> (\l -> (Left (lEpisodes l), lTitle l)) <$> looseEpisode name
    direct = case sTmdb hint of
      Just ident -> Just (ident, 100, "nfo_id")
      Nothing -> (\ident -> (ident, 100, "folder_tag")) <$> tmdbTagFromFolders folders
    byImdbOrTitle fileTitle = do
      byImdb <- case maybe (imdbTagFromFolders folders) Just (sImdb hint) of
        Nothing -> pure Nothing
        Just imdb -> either (const Nothing) Just <$> findShowByImdb api imdb
      case byImdb of
        Just ident -> pure (Right (ident, 95, "imdb_find"))
        Nothing -> case maybe fileTitle Just (sTitle hint) of
          Nothing -> pure (Left NoShowHint)
          Just raw -> do
            let (cleaned, fromTitle) = cleanShowQuery raw
                year = maybe (sYear hint) Just fromTitle
            if T.null cleaned
              then pure (Left NoShowHint)
              else do
                found <- searchShows api cleaned
                pure $ case found of
                  Left why -> Left (NoShowMatch why)
                  Right candidates -> case pickBest cPopularity [ (c, scoreShow cleaned year Nothing c) | c <- candidates ] of
                    Nothing -> Left (NoShowMatch "no single high-scoring match")
                    Just (c, s) -> Right (cId c, s, "title_year")
