-- | The checksum the library's file names carry: CRC-32 as zlib, gzip
-- and toybox's `crc32` compute it (polynomial 0xedb88320, reflected),
-- written as eight hex digits in lower case, which is how toybox
-- prints it.
--
-- It is computed here and not by running toybox, so the catalog needs
-- no program for it. "123456789" gives cbf43926, the value every
-- description of this checksum quotes (CrcSpec).
module Nixtune.Catalog.Crc
  ( crc32
  , hex
  , crcOfFile
  , crcOfFileWith
  ) where

import Control.Exception (IOException, try)
import Data.Array.Base (unsafeAt)
import Data.Array.Unboxed (UArray, listArray)
import Data.Bits (complement, shiftR, testBit, xor, (.&.))
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as BL
import Data.Word (Word32, Word8)
import Numeric (showHex)
import System.IO (IOMode (ReadMode), withBinaryFile)

table :: UArray Int Word32
table = listArray (0, 255) (map entry [ 0 .. 255 ])
  where
    entry :: Word32 -> Word32
    entry n = iterate turn n !! 8
    turn c = if testBit c 0 then 0xedb88320 `xor` (c `shiftR` 1) else c `shiftR` 1

step :: Word32 -> Word8 -> Word32
step c b = unsafeAt table (fromIntegral ((c `xor` fromIntegral b) .&. 0xff)) `xor` (c `shiftR` 8)

-- | The checksum of some bytes.
crc32 :: BL.ByteString -> Word32
crc32 = complement . BL.foldlChunks (BS.foldl' step) 0xffffffff

-- | Eight hex digits, lower case.
hex :: Word32 -> String
hex w = let h = showHex w "" in replicate (8 - length h) '0' <> h

-- | The checksum of a file, read a megabyte at a time.
crcOfFile :: FilePath -> IO (Either String String)
crcOfFile = crcOfFileWith (\_ -> pure ())

-- | The same, telling `sofar` after every read how many bytes of the
-- file have been read. A caller that wants to say how a long read is
-- going keeps the number and looks at it from another thread
-- (Filebort.Plan, probeFileSaying). This is in filebort's copy of this
-- module only; nixtune's has crcOfFile alone.
crcOfFileWith :: (Integer -> IO ()) -> FilePath -> IO (Either String String)
crcOfFileWith sofar path = do
  r <- try $ withBinaryFile path ReadMode $ \h ->
    let loop !c !n = do
          chunk <- BS.hGetSome h 1048576
          if BS.null chunk
            then pure c
            else do
              let n' = n + fromIntegral (BS.length chunk)
              sofar n'
              loop (BS.foldl' step c chunk) n'
     in loop 0xffffffff (0 :: Integer)
  pure $ case r of
    Left (e :: IOException) -> Left (show e)
    Right c -> Right (hex (complement c))
