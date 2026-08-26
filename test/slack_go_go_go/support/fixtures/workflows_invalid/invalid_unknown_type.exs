# Invalid: the step type is not registered.
import SlackGoGoGo.DSL

workflow "invalid-unknown-type" do
  step(:a, :totally_unknown, channel: "C1")
  step(:b, :filter, where: has_reaction("eyes"))
end
