{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import qualified Data.Text as Text
import Ollama.Client ()
import Ollama.Native.Contracts (mkModel, modelText)
import Test.Hspec (describe, hspec, it, shouldBe)
import Test.QuickCheck (NonEmptyList (NonEmpty), property)

main :: IO ()
main = hspec $ describe "public API dependency" $ do
  it "accepts the fixture model" $
    fmap modelText (mkModel "fixture") `shouldBe` Just "fixture"
  it "preserves generated model identifiers" $
    property $ \(NonEmpty letters) ->
      let name = Text.pack (map (\flag -> if flag then 'a' else 'b') letters)
      in fmap modelText (mkModel name) == Just name
