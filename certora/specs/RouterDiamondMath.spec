// Settlement and carried-remainder arithmetic of the Router Diamond (LibRewards). The index arithmetic is the
// unchanged V1 LibIndexMath, already covered by IndexMath.spec.
methods {
    function settlementDelta(uint16, uint256, uint256) external returns (uint256, uint256) envfree;
    function addScaled(uint256, uint256, uint256, uint256) external returns (uint256, uint256) envfree;
}

definition RAY() returns mathint = 1000000000000000000000000000;
definition MAX_LIABILITY() returns mathint = 79228162514264337593543950335;

rule settlementQuotientAndRemainderReconstructInput(uint16 weight, uint256 indexDeltaRay, uint256 priorRemainderRay) {
    require weight <= 12500;
    require priorRemainderRay < RAY();
    mathint numerator = to_mathint(weight) * indexDeltaRay + priorRemainderRay;
    require numerator <= MAX_LIABILITY() * RAY();

    uint256 newlyAccrued;
    uint256 remainderRay;
    newlyAccrued, remainderRay = settlementDelta@withrevert(weight, indexDeltaRay, priorRemainderRay);
    assert !lastReverted, "valid settlement inputs never revert";
    assert to_mathint(newlyAccrued) * RAY() + remainderRay == numerator, "nothing is created or lost";
    assert remainderRay < RAY(), "the carried remainder stays normalized";
}

rule settlementFitsThePackedSlot(uint16 weight, uint256 indexDeltaRay, uint256 priorRemainderRay) {
    require weight <= 12500;
    require priorRemainderRay < RAY();
    require to_mathint(weight) * indexDeltaRay + priorRemainderRay <= MAX_LIABILITY() * RAY();

    uint256 newlyAccrued;
    uint256 remainderRay;
    newlyAccrued, remainderRay = settlementDelta(weight, indexDeltaRay, priorRemainderRay);
    assert to_mathint(newlyAccrued) <= MAX_LIABILITY(), "accrual within the liability bound fits 128 bits";
    assert to_mathint(remainderRay) < 2 ^ 128, "the remainder fits 128 bits";
}

rule addScaledIsExactAndNormalized(uint256 amountA, uint256 remainderA, uint256 amountB, uint256 remainderB) {
    require remainderA < RAY() && remainderB < RAY();
    require to_mathint(amountA) + amountB + 1 <= max_uint256;

    uint256 amount;
    uint256 remainderRay;
    amount, remainderRay = addScaled@withrevert(amountA, remainderA, amountB, remainderB);
    assert !lastReverted;
    assert to_mathint(amount) * RAY() + remainderRay
        == (to_mathint(amountA) + amountB) * RAY() + remainderA + remainderB, "value is preserved";
    assert remainderRay < RAY(), "remainder is normalized";
}
