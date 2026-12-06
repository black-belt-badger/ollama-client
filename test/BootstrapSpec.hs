{-# LANGUAGE OverloadedStrings #-}
module BootstrapSpec (spec) where

import qualified Data.Text as Text
import Ollama.Native.Client ()
import Ollama.Native.Contracts (mkModel, modelText)
import Test.Hspec
import Test.QuickCheck (NonEmptyList (NonEmpty), forAll, listOf1, arbitrary, resize)
import Test.Hspec.QuickCheck (modifyMaxSuccess)

spec :: Spec
spec = describe "public API dependency" $ do
  it "accepts the fixture model" $
    fmap modelText (mkModel "fixture") `shouldBe` Just "fixture"
  modifyMaxSuccess (const 40) $
    it "preserves generated model identifiers" $
      forAll (NonEmpty <$> resize 32 (listOf1 arbitrary)) $ \(NonEmpty letters) ->
        let name = Text.pack (map (\flag -> if flag then 'a' else 'b') letters)
        in fmap modelText (mkModel name) == Just name
