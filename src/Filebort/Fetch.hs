-- | The web, through curl. A URL or a header can carry a key (subdl
-- and fanart.tv take theirs in the URL, TMDB in a header), so neither
-- is ever an argument of curl, where any account on the machine could
-- read it: both go to curl's standard input as a config file ("-K -").
-- What curl complains with is said only with the keys taken out.
module Filebort.Fetch
  ( Net (..)
  , get
  , download
  , scrub
  , pause
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString (ByteString)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Nixtune.Catalog.Child (capture)
import System.Directory (removeFile, renameFile)
import Control.Exception (IOException, try)

-- | What the stages that reach the web are given.
data Net = Net
  { nCurl :: !FilePath
  , nTmdbToken, nSubToken, nFanartToken :: !(Maybe Text)
  , nSubDelayMs, nTmdbThrottleMs, nFanartThrottleMs :: !Int
  , nArtMovies, nArtTv :: ![Text]
  -- ^ the kinds of artwork wanted, as FILEBORT_ART_MOVIES and
  -- FILEBORT_ART_TV give them
  }

pause :: Int -> IO ()
pause ms = threadDelay (max 0 ms * 1000)

quoted :: Text -> Text
quoted v = "\"" <> T.replace "\"" "\\\"" (T.replace "\\" "\\\\" (T.filter (`notElem` ("\r\n" :: String)) v)) <> "\""

settings :: [Text] -> Text -> [(Text, Text)] -> ByteString
settings headers url more = encodeUtf8 (T.unlines ([ "url = " <> quoted url ] <> [ "header = " <> quoted h | h <- headers ] <> [ k <> " = " <> quoted v | (k, v) <- more ]))

-- | A reason with every secret in it replaced.
scrub :: Net -> String -> String
scrub net why = T.unpack (foldl (\acc secret -> if T.null secret then acc else T.replace secret "[key]" acc) (T.pack why) [ k | Just k <- [ nTmdbToken net, nSubToken net, nFanartToken net ] ])

-- | The body at a URL. Anything but success is a reason.
get :: Net -> [Text] -> Text -> IO (Either String ByteString)
get net headers url = either (Left . scrub net) Right <$> capture 60 (nCurl net) [ "-fsSL", "--max-time", "30", "-K", "-" ] (settings headers url [])

-- | What is at a URL, into a file: written beside it as .part and
-- renamed when whole.
download :: Net -> Text -> FilePath -> IO (Either String ())
download net url dest = do
  let part = dest <> ".part"
  got <- capture 180 (nCurl net) [ "-fsSL", "--max-time", "120", "-K", "-" ] (settings [] url [ ("output", T.pack part) ])
  case got of
    Left why -> do
      _ <- try (removeFile part) :: IO (Either IOException ())
      pure (Left (scrub net why))
    Right _ -> either (\(e :: IOException) -> Left (show e)) Right <$> try (renameFile part dest)
