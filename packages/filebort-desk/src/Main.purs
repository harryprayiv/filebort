module Main (main) where

import Prelude

import Data.Foldable (for_)
import Data.Tuple (Tuple(..))
import Deku.Toplevel (runInBody)
import Desk.Model (Action(..), initial, update)
import Desk.Run (run)
import Desk.View (app)
import Effect (Effect)
import Effect.Ref as Ref
import FRP.Event (create)

-- | The state is held in one place and changed in one place: what
-- | happened goes to `update`, the state it gives is shown, and what it
-- | asks for is run, which in time says what happened next.
main :: Effect Unit
main = do
  held <- Ref.new initial
  shown <- create
  let
    dispatch :: Action -> Effect Unit
    dispatch action = do
      before <- Ref.read held
      let Tuple after asks = update action before
      Ref.write after held
      shown.push after
      for_ asks (run dispatch)
  -- The row that last had the focus, for the lists that draw only the
  -- rows in view (Desk.View.keepFocus).
  focused <- Ref.new ""
  runInBody (app dispatch focused shown.event)
  dispatch Start
